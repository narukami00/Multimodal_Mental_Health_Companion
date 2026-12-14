import '../../services/edge_pack.dart';
import '../camera/face_hint.dart';
import '../profile/edge_setting.dart';
import '../camera/self_view.dart';
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/models/consent.dart';
import '../../core/models/face_now.dart';
import '../../core/models/reading_timeline.dart';
import '../../core/models/safety_assessment.dart';
import '../../core/models/session_input.dart';
import '../../core/models/session_record.dart';
import '../../core/theme/solace_palette.dart';
import '../../core/widgets/page_back_button.dart';
import '../../services/journal_analysis_client.dart';
import '../../services/face_reader.dart';
import '../../services/pcm_audio_recorder_service.dart';
import '../../services/phone_speech.dart';
import '../../services/phone_transcriber.dart';
import '../../services/platform_frame_source.dart';
import '../../services/video_frame_service.dart';
import '../consent/consent_controller.dart';
import '../consent/emotion_consent_sheets.dart';
import '../profile/profile_controller.dart';
import '../safety/safety_controller.dart';
import '../safety/support_resources_page.dart';
import '../sessions/session_controller.dart';
import 'journal_ui.dart';
import 'journal_saved_page.dart';

enum _Phase { ready, recording, analysing, done, failed }

/// Voice or video check-in. Only local models see the recording.
class JournalCapturePage extends StatefulWidget {
  const JournalCapturePage({
    required this.mode,
    required this.sessionController,
    required this.safetyController,
    required this.consentController,
    this.profileController,
    this.client,
    this.recorder,
    this.frameSource,
    this.transcriberFor,
    this.faceReader,
    this.phoneFaceDirectory,
    super.key,
  }) : assert(mode != CaptureMode.text);

  /// Replaceable for tests: where the offline speech and camera models live, and how to get a transcriber from them.
  final Future<PhoneTranscriber?> Function()? transcriberFor;

  final CaptureMode mode;
  final SessionController sessionController;
  final SafetyController safetyController;
  final ConsentController consentController;
  final ProfileController? profileController;

  /// Replaceable for tests.
  final JournalAnalysisClient? client;
  final PcmAudioRecorderService? recorder;
  final FrameSource? frameSource;

  /// Replaceable local face reader and model directory for tests.
  final FaceReader? faceReader;
  final Future<String?> Function()? phoneFaceDirectory;

  @override
  State<JournalCapturePage> createState() => _JournalCapturePageState();
}

class _JournalCapturePageState extends State<JournalCapturePage> {
  Color get _ink => SolaceColors.from(context).ink;
  Color get _soft => SolaceColors.from(context).mutedInk;
  static const _warm = Color(0xFFFFB534);
  static const _maxSeconds = 170;

  late final JournalAnalysisClient _client =
      widget.client ??
      JournalAnalysisClient(
        emotionConsentGranted: () =>
            widget.consentController.isGranted(ConsentKey.emotionEstimate),
        faceConsentGranted: () =>
            widget.consentController.isGranted(ConsentKey.faceFeatures),
      );
  late final PcmAudioRecorderService _recorder =
      widget.recorder ?? PcmAudioRecorderService();
  late final FrameSource _frames = widget.frameSource ?? PlatformFrameSource();

  _Phase _phase = _Phase.ready;
  bool get _video => widget.mode == CaptureMode.video;

  final _pcm = BytesBuilder(copy: false);
  Uint8List?
  _held; // the finished recording, in memory only, so a failed upload can be retried
  DateTime? _audioStarted;
  bool get _canReadFace =>
      _faceAllowed &&
      !_privateOnly &&
      _route == EdgePack.instance.generation &&
      widget.consentController.isGranted(ConsentKey.faceFeatures) &&
      widget.consentController.isGranted(ConsentKey.emotionEstimate);
  StreamSubscription<Uint8List>? _audioSub;
  StreamSubscription<Uint8List>? _frameSub;
  StreamSubscription<double>? _levelSub;
  Timer? _clock;
  int _seconds = 0;
  double _level = 0;
  Uint8List? _preview;
  bool _faceAllowed = false;
  bool? _faceUsable;
  FaceNow? _faceNow; // the live face reading (shown as a hint)
  final _faceMoments =
      <
        FaceMoment
      >[]; // the live readings over the recording, kept with the entry's reading
  DateTime _lastFaceAsk = DateTime.fromMillisecondsSinceEpoch(0);
  bool _askingFace = false;
  DateTime _lastFrameSent = DateTime.fromMillisecondsSinceEpoch(0);
  late String _recordingId;
  String _message = '';
  SessionRecord? _saved;
  bool _cameraActive = false;
  bool _needsModel = false;

  // The person said no to emotion reading, so this entry is only written down, on this phone: nothing is sent anywhere.
  bool _privateJournal = false;
  int _route = 0;
  bool _privateOnly = false;

  // Reading the face on the phone (only when the person chose that and the camera models are installed).
  bool _phoneFace = false;
  Float32List?
  _faceVector; // the pooled 1,400 numbers for the recording being held
  bool _readingFrame = false;
  FaceReader get _faceReader => widget.faceReader ?? PhoneFace.reader;

  String?
  _heldWords; // what the phone wrote for the recording being held (asked once, kept for a retry)
  bool _heldWordsTried = false;

  Future<String?> _phoneWordsFor(Uint8List pcm) async {
    if (!_heldWordsTried) {
      _heldWords = await _writeDownOnPhone(pcm);
      _heldWordsTried = true;
    }
    return _heldWords;
  }

  /// What the phone can write down by itself, or null when its speech model is not installed or heard nothing.
  Future<String?> _writeDownOnPhone(Uint8List pcm) async {
    final transcriber =
        await (widget.transcriberFor ?? PhoneSpeech.transcriber)();
    return transcriber?.transcribe(pcm);
  }

  @override
  void dispose() {
    _clock?.cancel();
    unawaited(_audioSub?.cancel());
    unawaited(_frameSub?.cancel());
    unawaited(_levelSub?.cancel());
    unawaited(_recorder.stopRecording());
    unawaited(_frames.stop());
    if (_phoneFace) {
      _faceReader.reset();
      unawaited(
        _faceReader.close(),
      ); // the camera models are only held while a video journal is open
    }
    if (widget.recorder == null) _recorder.dispose();
    super.dispose();
  }

  bool _starting = false;
  bool _confirmingExit = false;
  BuildContext? _exitDialog;

  Future<void> _start() async {
    if (_starting || _phase != _Phase.ready) return;
    setState(() => _starting = true);
    try {
      await _beginCapture();
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _beginCapture() async {
    _route = EdgePack.instance.generation;
    final consent = widget.consentController;
    final emotionAllowed =
        !_privateJournal && await askEmotionConsent(context, consent);
    if (!mounted) return;
    final phoneCanWrite =
        await (widget.transcriberFor ?? PhoneSpeech.transcriber)() != null;
    if (!mounted) return;
    _needsModel = !phoneCanWrite;
    if (_needsModel) {
      setState(
        () => _message =
            'Install speech models under Recording & privacy, or write a text entry.',
      );
      return;
    }
    _privateOnly = !emotionAllowed;
    _cameraActive = false;
    _faceAllowed = false;
    if (_video && !_privateOnly && EdgePack.instance.ready) {
      _faceAllowed =
          consent.isGranted(ConsentKey.faceFeatures) ||
          await askFaceConsent(context, consent);
      if (!mounted) return;
    }
    _phoneFace = false;
    _faceVector = null;
    var faceNote = '';
    if (_video && _faceAllowed) {
      final directory =
          await (widget.phoneFaceDirectory ??
              PhoneFace.directoryForPhoneReading)();
      if (directory != null) {
        _phoneFace = await _faceReader.start(directory);
        if (!_phoneFace) {
          faceNote = 'Face reading unavailable. Using voice and words only.';
        }
      }
      if (!mounted) return;
    }
    _recordingId = DateTime.now().microsecondsSinceEpoch.toString();
    _pcm.clear();
    _held = null;
    _heldWords = null;
    _heldWordsTried = false;
    _seconds = 0;
    _message = faceNote;
    _preview = null;
    _faceUsable = null;
    _faceNow = null;
    _faceMoments.clear();
    _lastFaceAsk = DateTime.fromMillisecondsSinceEpoch(0);
    final started = await _recorder.startRecording();
    if (!mounted) return;
    if (!started) {
      setState(
        () => _message =
            'Microphone unavailable. Check its permission and try again.',
      );
      return;
    }
    _audioStarted = DateTime.now();
    _audioSub = _recorder.audioStream.listen(_pcm.add);
    _levelSub = _recorder.amplitudeStream.listen((value) {
      if (mounted) setState(() => _level = value.clamp(0.0, 1.0));
    });
    if (_video && (_faceAllowed || _privateJournal)) {
      final cameraStarted = await _frames.start();
      if (!mounted) return;
      if (cameraStarted) {
        _cameraActive = true;
        _frameSub = _frames.frames.listen(_onFrame);
      } else {
        _message =
            'The camera could not be opened, so this will be a voice entry.';
      }
    } else if (_video && !_faceAllowed) {
      _message = 'Camera stays off — recording voice only.';
    }
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _seconds++);
      if (_seconds >= _maxSeconds) unawaited(_stop());
    });
    setState(() => _phase = _Phase.recording);
  }

  void _onFrame(Uint8List jpeg) {
    if (!mounted) return;
    setState(() => _preview = jpeg);
    if (_privateOnly || _route != EdgePack.instance.generation || !_phoneFace) {
      return;
    }
    final now = DateTime.now();
    const gap = Duration(milliseconds: 350);
    final recording = _recordingId;
    if (_canReadFace && now.difference(_lastFrameSent) >= gap) {
      _lastFrameSent = now;
      if (_phoneFace) {
        // Read on the phone: the picture goes no further than this call; only numbers are kept.
        if (!_readingFrame) {
          _readingFrame = true;
          unawaited(
            _faceReader
                .addJpeg(jpeg)
                .then((reading) {
                  if (mounted &&
                      _canReadFace &&
                      recording == _recordingId &&
                      reading != null) {
                    setState(() => _faceUsable = reading.usable);
                    if (reading.usable) {
                      _askPhoneFace();
                    } else {
                      _faceNow = null;
                    }
                  }
                })
                .whenComplete(() => _readingFrame = false),
          );
        }
      }
    }
  }

  /// Read a short rolling window for the hint and expression timeline.
  void _askPhoneFace() {
    final now = DateTime.now();
    if (_privateOnly ||
        _askingFace ||
        now.difference(_lastFaceAsk) < const Duration(milliseconds: 2500)) {
      return;
    }
    final recent = _faceReader.pooledRecent(now: now);
    if (recent == null) return;
    final recording = _recordingId;
    _askingFace = true;
    _lastFaceAsk = now;
    unawaited(
      _client
          .readFaceVector(_recordingId, recent)
          .then((face) {
            if (mounted &&
                _canReadFace &&
                _faceUsable != false &&
                recording == _recordingId &&
                face != null &&
                _phase == _Phase.recording) {
              setState(() => _showFace(face));
            }
          })
          .whenComplete(() => _askingFace = false),
    );
  }

  /// Shows a live face reading and keeps it, at most one every two seconds, for the entry's "how it moved" view.
  void _showFace(FaceNow face) {
    _faceNow = face;
    final second = _audioStarted == null
        ? _seconds
        : DateTime.now().difference(_audioStarted!).inSeconds;
    if (_faceMoments.isNotEmpty && second - _faceMoments.last.second < 2) {
      return;
    }
    final hel = face.heavyEvenLight;
    _faceMoments.add(
      FaceMoment(
        second: second,
        mood: face.mood,
        light: face.valence == null ? null : hel[2] - hel[0],
      ),
    );
  }

  bool get _hasRecording =>
      _phase == _Phase.recording || (_phase == _Phase.failed && _held != null);

  Future<void> _requestExit({bool startOver = false}) async {
    if (_confirmingExit || _starting) return;
    if (!_hasRecording) {
      if (startOver) {
        _reset();
        return;
      }
      Navigator.of(context).maybePop();
      return;
    }
    _confirmingExit = true;
    final live = _phase == _Phase.recording;
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialog) {
        _exitDialog = dialog;
        return AlertDialog(
          scrollable: true,
          title: Text(live ? 'Stop and discard?' : 'Discard recording?'),
          content: Text(
            live
                ? 'Recording continues while you decide. Discarding won’t save a journal entry.'
                : 'You won’t be able to retry this recording.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(live ? 'Keep recording' : 'Go back'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialog, true),
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(dialog).colorScheme.error,
              ),
              child: const Text('Discard recording'),
            ),
          ],
        );
      },
    );
    _exitDialog = null;
    _confirmingExit = false;
    if (!mounted || discard != true || !_hasRecording) return;
    _clock?.cancel();
    if (live) {
      setState(() {
        _phase = _Phase.ready;
        _starting = true;
      });
      await _audioSub?.cancel();
      await _levelSub?.cancel();
      await _frameSub?.cancel();
      await Future.wait([_recorder.stopRecording(), _frames.stop()]);
      if (!mounted) return;
      _pcm.clear();
      _starting = false;
    }
    _reset();
    if (!startOver && Navigator.canPop(context)) Navigator.pop(context);
  }

  Future<void> _stop() async {
    if (_phase != _Phase.recording) return;
    setState(() => _phase = _Phase.analysing);
    // The duration limit can fire while the exit question is visible.
    final dialog = _exitDialog;
    if (dialog != null &&
        dialog.mounted &&
        ModalRoute.of(dialog)?.isCurrent == true) {
      Navigator.pop(dialog, false);
    }
    _clock?.cancel();
    unawaited(_audioSub?.cancel());
    unawaited(_frameSub?.cancel());
    unawaited(_levelSub?.cancel());
    await _recorder.stopRecording();
    await _frames.stop();
    _held = _pcm.takeBytes();
    if (_phoneFace) {
      for (var i = 0; i < 20 && _readingFrame; i++) {
        await Future<void>.delayed(
          const Duration(milliseconds: 50),
        ); // let a frame that is being read finish
      }
      _faceVector = _faceReader.pooled();
    }
    if (!mounted) return;
    if (_held!.length < 16000 * 2) {
      setState(() {
        _phase = _Phase.failed;
        _message =
            'That was too short to write down. Try again and say a little more.';
        _held = null;
      });
      return;
    }
    await _analyse();
  }

  Future<void> _analyse() async {
    final pcm = _held;
    if (pcm == null) return;
    setState(() => _phase = _Phase.analysing);
    if (_privateOnly || !EdgePack.instance.ready) {
      return _saveTranscriptOnly(pcm);
    }
    final faceVector = _canReadFace ? _faceVector : null;
    if (faceVector != null && _route == EdgePack.instance.generation) {
      await _client.stageLocalFaceFeatures(_recordingId, faceVector);
      if (mounted && _canReadFace && _audioStarted != null && _phoneFace) {
        _client.setLocalWindows(
          _recordingId,
          _faceReader.windows(_audioStarted!, pcm.length),
        );
      }
    }
    if (!mounted) return;
    if (_route != EdgePack.instance.generation) {
      return _saveTranscriptOnly(pcm);
    }
    final analysis = await _client.analyzeAudio(
      _recordingId,
      pcm,
      faceRead: _canReadFace && faceVector != null,
    );
    if (!mounted) return;
    if (_route != EdgePack.instance.generation) {
      return _saveTranscriptOnly(pcm);
    }
    if (analysis == null) {
      // Preserve the words even when the emotion model fails. No new upload queue.
      return _saveTranscriptOnly(pcm);
    }
    if (analysis.transcript.isEmpty) {
      setState(() {
        _phase = _Phase.failed;
        _held = null;
        _message =
            "Couldn't make out any words. Try again closer to the microphone.";
      });
      return;
    }
    final session = await widget.sessionController.saveAnalyzed(
      mode: widget.mode,
      text: analysis.transcript,
      emotionResults: (id) => analysis.toResults(
        sessionId: id,
        faceMoments: _canReadFace ? List.of(_faceMoments) : null,
      ),
    );
    _held = null; // the recording is gone for good
    if (!mounted) return;
    setState(() {
      _phase = _Phase.done;
      _saved = session;
    });
    final level = switch (analysis.safety) {
      'urgent_support' => SafetyLevel.urgentSupport,
      'support_suggested' => SafetyLevel.supportSuggested,
      _ => null,
    };
    if (level != null) {
      final assessment = await widget.safetyController.assessSignal(
        source: 'journal',
        assessment: SafetyAssessment(
          level: level,
          matchedSignals: const ['local_safety_gate'],
        ),
      );
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SupportResourcesPage(
            safetyController: widget.safetyController,
            profileController: widget.profileController,
            assessment: assessment,
          ),
        ),
      );
    }
  }

  /// Writes the recording down on the phone and keeps only the words: no emotion reading, and nothing sent anywhere.
  Future<void> _saveTranscriptOnly(Uint8List pcm) async {
    String? transcript;
    try {
      transcript = await _phoneWordsFor(pcm);
    } catch (_) {
      // Keep the recording in memory so the user can retry locally.
    }
    if (!mounted) return;
    final words = transcript;
    if (words == null) {
      _heldWordsTried = false;
      setState(() {
        _phase = _Phase.failed;
        _message =
            'Local transcription unavailable. Check the speech model and retry before leaving this page.';
      });
      return;
    }
    if (words.trim().isEmpty) {
      setState(() {
        _phase = _Phase.failed;
        _held = null;
        _message =
            "Couldn't make out any words. Try again closer to the microphone.";
      });
      return;
    }
    final SessionRecord session;
    try {
      final mode = _video && !_cameraActive ? CaptureMode.voice : widget.mode;
      final private =
          _privateOnly ||
          _privateJournal ||
          !widget.consentController.isGranted(ConsentKey.emotionEstimate);
      session = private
          ? await widget.sessionController.saveSession(
              mode: mode,
              text: words,
              isPrivate: true,
            )
          : await widget.sessionController.saveAnalyzed(
              mode: mode,
              text: words,
              emotionResults: (_) => const [],
            );
    } catch (_) {
      if (mounted) {
        setState(() {
          _phase = _Phase.failed;
          _message = 'Could not save on this device. Please retry.';
        });
      }
      return;
    }
    _held = null; // the recording is gone for good
    if (!mounted) return;
    setState(() {
      _phase = _Phase.done;
      _saved = session;
    });
    await _screenWords(words);
  }

  /// The same words check the server does, but on the phone, so a person in distress is met at once even offline.
  Future<void> _screenWords(String words) async {
    final assessment = await widget.safetyController.assessText(
      source: 'journal',
      text: words,
    );
    if (assessment.level == SafetyLevel.clear || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SupportResourcesPage(
          safetyController: widget.safetyController,
          profileController: widget.profileController,
          assessment: assessment,
        ),
      ),
    );
  }

  void _reset() {
    if (_phoneFace) {
      _phoneFace = false;
      _faceReader.reset();
      unawaited(_faceReader.close());
    }
    _faceAllowed = false;
    _faceNow = null;
    final keepPrivate = _phase != _Phase.done && _privateJournal;
    setState(() {
      _phase = _Phase.ready;
      _held = null;
      _heldWords = null;
      _heldWordsTried = false;
      _faceMoments.clear();
      _message = '';
      _saved = null;
      _privateJournal = keepPrivate;
      _privateOnly = false;
      _needsModel = false;
      _faceVector = null;
      _preview = null;
    });
  }

  String get _clockLabel {
    final m = (_seconds ~/ 60).toString().padLeft(2, '0');
    final s = (_seconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    final title = _video ? 'Video journal' : 'Voice journal';
    if (_phase == _Phase.done) {
      return JournalSavedPage(
        session: _saved!,
        sessionController: widget.sessionController,

        voiceOnly: _video && !_cameraActive,
        onAnother: _reset,
      );
    }
    return PopScope(
      canPop: !_starting && !_hasRecording,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _hasRecording) _requestExit();
      },
      child: Scaffold(
        backgroundColor: colors.background,
        body: JournalBackdrop(
          tint: _video ? JournalTint.video : JournalTint.voice,
          child: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          PageBackButton(
                            key: const ValueKey('journal-back'),
                            onPressed: _requestExit,
                          ),
                          Flexible(
                            flex: 3,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Text(
                                title,
                                style: TextStyle(
                                  fontSize: 19,
                                  fontWeight: FontWeight.w800,
                                  color: colors.ink,
                                ),
                              ),
                            ),
                          ),
                          if (_phase == _Phase.ready ||
                              _phase == _Phase.recording)
                            Flexible(
                              flex: 2,
                              child: Align(
                                alignment: Alignment.centerRight,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: colors.surface,
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  child: Text(
                                    _phase == _Phase.ready
                                        ? 'Ready'
                                        : '● Recording',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: _phase == _Phase.ready
                                          ? colors.mutedInk
                                          : Theme.of(context).colorScheme.error,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                      Expanded(child: _body()),
                      if (_phase == _Phase.ready)
                        PrivateJournalSwitch(
                          value: _privateJournal,
                          video: _video,
                          onChanged: _starting
                              ? null
                              : (v) {
                                  if (_starting || _phase != _Phase.ready) {
                                    return;
                                  }
                                  setState(() {
                                    _privateJournal = v;
                                    _message = '';
                                    _needsModel = false;
                                  });
                                },
                        ),
                      if (_phase == _Phase.recording && _privateOnly)
                        const Text(
                          'Private',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      if (_message.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Text(
                            _message,
                            key: const ValueKey('journal-message'),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              height: 1.4,
                              color: Color(0xFFB4522C),
                            ),
                          ),
                        ),
                      if (_phase == _Phase.ready && !_privateJournal)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Text(
                            _video
                                ? 'Check camera and microphone choices at start'
                                : '2 min 50 sec · no replies',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: colors.mutedInk,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      _controls(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _body() {
    switch (_phase) {
      case _Phase.ready:
        return Center(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _stage(idle: true),
                const SizedBox(height: 22),
                const TalkPromptLine(),
                const SizedBox(height: 14),
                Material(
                  color: SolaceColors.from(context).surface,
                  borderRadius: BorderRadius.circular(18),
                  clipBehavior: Clip.antiAlias,
                  child: ExpansionTile(
                    key: ValueKey(_needsModel),
                    initiallyExpanded: _needsModel,
                    shape: const Border(),
                    leading: const Icon(Icons.lock_outline_rounded, size: 20),
                    title: const Text('Recording & privacy'),
                    childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                    children: [
                      Text(
                        _privateJournal
                            ? 'Only the on-device speech model writes down this entry. Audio and camera frames are discarded.'
                            : 'Speech and optional camera readings stay on this phone. Audio is deleted after transcription. Camera frames are discarded.',
                        style: TextStyle(
                          color: SolaceColors.from(context).mutedInk,
                          height: 1.45,
                        ),
                      ),
                      const SizedBox(height: 10),
                      if (!EdgePack.instance.ready) const EdgeSetting(),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      case _Phase.recording:
        final trouble = _video && _faceAllowed && _faceUsable == false;
        final line = encouragement(seconds: _seconds, faceTrouble: trouble);
        return Center(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _stage(idle: false),
                const SizedBox(height: 14),
                Text(
                  '$_clockLabel / 02:50',
                  key: const ValueKey('journal-clock'),
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w800,
                    color: _ink,
                  ),
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 32,
                    vertical: 10,
                  ),
                  child: LinearProgressIndicator(
                    key: const ValueKey('journal-progress'),
                    value: (_seconds / _maxSeconds).clamp(0.0, 1.0),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 500),
                  child: Text(
                    line,
                    key: ValueKey(line),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.4,
                      fontWeight: FontWeight.w700,
                      color: trouble ? const Color(0xFFB4522C) : _soft,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      case _Phase.analysing:
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SoftDots(),
              SizedBox(height: 22),
              Text(
                'Writing it down…',
                key: ValueKey('journal-analysing'),
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: _ink,
                ),
              ),
            ],
          ),
        );
      case _Phase.done:
        throw StateError('Saved entries have their own page');
      case _Phase.failed:
        return const Center(
          child: Icon(
            Icons.mic_off_rounded,
            size: 52,
            color: Color(0xFFC9B79A),
          ),
        );
    }
  }

  /// The warm voice orb, or the live self view in a soft frame with a guide for the face.
  Widget _stage({required bool idle}) {
    if (!_video || (!idle && !_cameraActive)) {
      return VoiceOrb(
        key: const ValueKey('journal-waveform'),
        recording: !idle,
        level: _level,
      );
    }

    final trouble = !idle && _faceAllowed && _faceUsable == false;
    final ring = trouble ? const Color(0xFFE5896A) : Colors.white;
    final height = (MediaQuery.sizeOf(context).height * .48)
        .clamp(220.0, 360.0)
        .toDouble();
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: height * .75),
        child: AspectRatio(
          key: const ValueKey('journal-portrait-preview'),
          aspectRatio: 3 / 4,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(34),
              boxShadow: [
                BoxShadow(
                  color: (trouble ? const Color(0xFFE5896A) : _warm).withValues(
                    alpha: idle ? 0.28 : 0.4,
                  ),
                  blurRadius: 38,
                  spreadRadius: 2,
                ),
              ],
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(34),
                  child: Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFF685069), Color(0xFF302438)],
                      ),
                    ),
                    child: idle
                        ? const Center(
                            child: Icon(
                              Icons.videocam_outlined,
                              size: 42,
                              color: Colors.white,
                            ),
                          )
                        : SelfView(
                            source: _frames,
                            active: _phase == _Phase.recording,
                            fallbackFrame: _preview,
                            fallbackKey: const ValueKey('journal-preview'),
                            placeholder: const Center(
                              child: Icon(
                                Icons.videocam_outlined,
                                size: 44,
                                color: Colors.white,
                              ),
                            ),
                          ),
                  ),
                ),
                IgnorePointer(
                  child: CustomPaint(
                    painter: _FaceGuidePainter(
                      color: ring.withValues(alpha: idle ? 0.85 : 0.5),
                      dashed: idle || trouble,
                    ),
                  ),
                ),
                IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(34),
                      border: Border.all(color: ring, width: 2.5),
                    ),
                  ),
                ),

                Positioned(
                  left: 0,
                  right: 0,
                  top: 12,
                  child: Center(
                    child: FaceHint(
                      face: _faceNow,
                      consented: !idle && _canReadFace,
                    ),
                  ),
                ),
                if (idle)
                  const Positioned(
                    left: 0,
                    right: 0,
                    bottom: 10,
                    child: Center(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black38,
                          borderRadius: BorderRadius.all(Radius.circular(20)),
                        ),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          child: Text(
                            'Camera off until you start',
                            style: TextStyle(color: Colors.white, fontSize: 13),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _controls() {
    switch (_phase) {
      case _Phase.ready:
        return _primary(
          _video ? 'Start video journal' : 'Start recording',
          Icons.fiber_manual_record_rounded,
          _start,
          const ValueKey('journal-start'),
        );
      case _Phase.recording:
        return _primary(
          'Stop and save',
          Icons.stop_rounded,
          _stop,
          const ValueKey('journal-stop'),
        );
      case _Phase.analysing:
        return const SizedBox(height: 52);
      case _Phase.done:
        throw StateError('Saved entries have their own page');
      case _Phase.failed:
        return Column(
          children: [
            if (_held != null)
              _primary(
                'Try again',
                Icons.refresh_rounded,
                _analyse,
                const ValueKey('journal-retry'),
              ),
            TextButton(
              key: const ValueKey('journal-new'),
              onPressed: () => _requestExit(startOver: true),
              child: const Text('Start over'),
            ),
          ],
        );
    }
  }

  Widget _primary(String label, IconData icon, VoidCallback onTap, Key key) {
    return SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        key: key,
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 54),
          foregroundColor: _phase == _Phase.recording
              ? Colors.white
              : journalInk,
          backgroundColor: _phase == _Phase.recording
              ? const Color(0xFF992F39)
              : _warm,
          backgroundBuilder: (context, states, child) =>
              _phase == _Phase.recording ||
                  states.contains(WidgetState.disabled)
              ? child!
              : Ink(
                  decoration: const ShapeDecoration(
                    shape: StadiumBorder(),
                    gradient: LinearGradient(
                      colors: [Color(0xFFFFC75E), Color(0xFFFF9968)],
                    ),
                  ),
                  child: child,
                ),
        ),
        onPressed: _starting ? null : onTap,
        icon: Icon(icon, size: 20),
        label: Text(label),
      ),
    );
  }
}

/// A soft oval to line a face up with, dashed while getting ready.
class _FaceGuidePainter extends CustomPainter {
  _FaceGuidePainter({required this.color, required this.dashed});

  final Color color;
  final bool dashed;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromCenter(
      center: Offset(size.width / 2, size.height * 0.45),
      width: math.min(size.width * 0.6, size.height * .52),
      height: size.height * 0.68,
    );
    final path = Path()..addOval(rect);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..color = color;
    if (!dashed) {
      canvas.drawPath(path, paint);
      return;
    }
    for (final metric in path.computeMetrics()) {
      for (double d = 0; d < metric.length; d += 15) {
        canvas.drawPath(
          metric.extractPath(d, math.min(d + 8, metric.length)),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _FaceGuidePainter old) =>
      old.color != color || old.dashed != dashed;
}
