import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/models/consent.dart';
import '../../core/models/face_now.dart';
import '../../core/widgets/page_back_button.dart';
import '../../services/journal_analysis_client.dart';
import '../../services/platform_frame_source.dart';
import '../../services/video_frame_service.dart';
import '../consent/consent_controller.dart';
import '../consent/emotion_consent_sheets.dart';
import '../journal/emotion_reading_card.dart' show EmotionReadingCard;
import 'face_hint.dart';
import 'self_view.dart';

/// A just-for-fun page: the person makes faces at the front camera and sees how they read. Frames go to the
/// companion server about twice a second and nothing is stored. Leaving the page clears the server's short memory.
///
/// Needs the same two yeses as the rest of the face reading (emotion reading and face reading). Without them the page
/// says so and offers the existing consent sheet. The camera runs only while the page is on screen and the app is open.
class FacePlaygroundPage extends StatefulWidget {
  const FacePlaygroundPage({
    required this.consentController,
    this.client,
    this.frameSource,
    this.frameGap = const Duration(milliseconds: 500),
    super.key,
  });

  final ConsentController consentController;

  /// Replaceable for tests: where frames are sent.
  final JournalAnalysisClient? client;

  /// Replaceable for tests: the camera.
  final FrameSource? frameSource;

  /// The least time between frames sent (about two a second by default).
  final Duration frameGap;

  @override
  State<FacePlaygroundPage> createState() => _FacePlaygroundPageState();
}

class _FacePlaygroundPageState extends State<FacePlaygroundPage>
    with WidgetsBindingObserver {
  static const _ink = Color(0xFF3A3125);
  static const _soft = Color(0xFF8A7A61);
  static const _cream = Color(0xFFFEFCE8);

  late final JournalAnalysisClient _client =
      widget.client ??
      JournalAnalysisClient(
        emotionConsentGranted: () =>
            widget.consentController.isGranted(ConsentKey.emotionEstimate),
        faceConsentGranted: () =>
            widget.consentController.isGranted(ConsentKey.faceFeatures),
      );
  late final FrameSource _frames = widget.frameSource ?? PlatformFrameSource();
  final ValueNotifier<Uint8List?> _preview = ValueNotifier<Uint8List?>(null);

  StreamSubscription<Uint8List>? _sub;
  Animation<double>? _cover;
  DateTime _lastSent = DateTime.fromMillisecondsSinceEpoch(0);
  bool _busy = false;
  bool _running = false;
  bool _everStarted = false;
  bool _resumeWanted = false;
  bool _cameraFailed = false;
  bool _unavailable = false;
  bool _noFace = false;
  FaceNow? _face;

  bool get _consented =>
      widget.consentController.isGranted(ConsentKey.emotionEstimate) &&
      widget.consentController.isGranted(ConsentKey.faceFeatures);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_start());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Another page (or a consent sheet) on top of this one covers it: the camera closes until it is visible again.
    final cover = ModalRoute.of(context)?.secondaryAnimation;
    if (!identical(cover, _cover)) {
      _cover?.removeStatusListener(_onCover);
      _cover = cover;
      cover?.addStatusListener(_onCover);
    }
  }

  void _onCover(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      unawaited(_stop());
    } else if (status == AnimationStatus.dismissed) {
      unawaited(_start());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_resumeWanted) unawaited(_start());
    } else {
      _resumeWanted = _running;
      unawaited(_stop());
    }
  }

  Future<void> _start() async {
    if (_running || !_consented || !mounted) return;
    _running = true;
    _everStarted = true;
    final ok = await _frames.start();
    if (!mounted || !ok) {
      _running = false;
      if (mounted && !ok) setState(() => _cameraFailed = true);
      if (ok) await _frames.stop();
      return;
    }
    _sub = _frames.frames.listen(_onFrame);
    setState(() => _cameraFailed = false);
  }

  Future<void> _stop() async {
    final was = _running;
    _running = false;
    await _sub?.cancel();
    _sub = null;
    if (was) await _frames.stop();
  }

  void _onFrame(Uint8List jpeg) {
    if (!mounted) return;
    _preview.value = jpeg;
    final now = DateTime.now();
    if (_busy || now.difference(_lastSent) < widget.frameGap) return;
    _lastSent = now;
    _busy = true;
    unawaited(
      _client
          .playgroundFrame(jpeg)
          .then((reply) {
            if (!mounted) return;
            setState(() {
              _unavailable = reply == null;
              if (reply != null) {
                _face = reply.face;
                _noFace = reply.face == null;
              }
            });
          })
          .whenComplete(() => _busy = false),
    );
  }

  Future<void> _allow() async {
    final agreed = await askFaceConsent(context, widget.consentController);
    if (!mounted) return;
    setState(() {});
    if (agreed) unawaited(_start());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cover?.removeStatusListener(_onCover);
    _sub?.cancel();
    if (_running) unawaited(_frames.stop());
    _running = false;
    // Nothing is kept on the server either: clear the playground's short memory only if it ran.
    if (_everStarted) unawaited(_client.resetPlayground());
    _preview.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _cream,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        foregroundColor: _ink,
        leading: const PageBackButton(),
        title: const Text(
          'Face playground',
          style: TextStyle(fontWeight: FontWeight.w800, color: _ink),
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          children: [
            const Text(
              'Make a silly face and see how it reads.',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: _ink,
              ),
            ),
            const SizedBox(height: 14),
            if (!_consented)
              _consentPrompt()
            else ...[
              _cameraView(),
              const SizedBox(height: 14),
              _readout(),
            ],
            const SizedBox(height: 16),
            const Text(
              'Just for fun. Nothing is saved.',
              key: ValueKey('playground-note'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: _soft,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _consentPrompt() {
    return Container(
      key: const ValueKey('playground-consent'),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: const Color(0x33E2C185)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Face reading is off. Turn it on to try this.',
            style: TextStyle(
              fontSize: 14,
              height: 1.4,
              fontWeight: FontWeight.w700,
              color: _ink,
            ),
          ),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('playground-allow'),
            onPressed: _allow,
            child: const Text('Allow camera reading'),
          ),
        ],
      ),
    );
  }

  Widget _cameraView() {
    final message = _cameraFailed
        ? 'The camera could not be opened.'
        : _unavailable
        ? 'The face playground is resting right now. Try again in a little while.'
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Container(
            width: 220,
            height: 290,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: const Color(0xFFFFE0B2),
              borderRadius: BorderRadius.circular(34),
            ),
            child: SelfView(
              source: _frames,
              active: _running,
              fallbackListenable: _preview,
              fallbackKey: const ValueKey('playground-preview'),
              placeholder: const Center(
                child: Icon(
                  Icons.face_retouching_natural_outlined,
                  size: 44,
                  color: Color(0xFFB57A12),
                ),
              ),
            ),
          ),
        ),
        if (message != null) ...[
          const SizedBox(height: 10),
          Text(
            message,
            key: const ValueKey('playground-message'),
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 13,
              height: 1.4,
              fontWeight: FontWeight.w700,
              color: _soft,
            ),
          ),
        ],
      ],
    );
  }

  Widget _readout() {
    final face = _face;
    if (face == null) {
      return Text(
        _noFace && _running ? "Can't see a face yet. Look at the camera." : '',
        key: const ValueKey('playground-noface'),
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: _soft,
        ),
      );
    }
    final top = face.top(2);
    return Container(
      key: const ValueKey('playground-readout'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: const Color(0x33E2C185)),
      ),
      child: Column(
        children: [
          Text(
            face.word,
            key: const ValueKey('playground-word'),
            style: const TextStyle(
              fontSize: 34,
              fontWeight: FontWeight.w900,
              color: _ink,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            face.hintText,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: _soft,
            ),
          ),
          const SizedBox(height: 14),
          FaceBar(face: face, width: 220, height: 10),
          const SizedBox(height: 6),
          const Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Heavy', style: TextStyle(fontSize: 11, color: _soft)),
              Text('Even', style: TextStyle(fontSize: 11, color: _soft)),
              Text('Light', style: TextStyle(fontSize: 11, color: _soft)),
            ],
          ),
          if (top.isNotEmpty) ...[
            const SizedBox(height: 14),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              children: [
                for (final e in top)
                  Container(
                    key: ValueKey('playground-chip-${e.key}'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF4DC),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '${EmotionReadingCard.plainFeeling(e.key)} '
                      '${(e.value * 100).round()}%',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: _ink,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
