import '../../services/edge_pack.dart';
import '../../services/local_face_session.dart';
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/models/consent.dart';
import '../../core/models/face_now.dart';
import '../../core/theme/solace_palette.dart';
import '../../core/widgets/page_back_button.dart';
import '../../services/journal_analysis_client.dart';
import '../../services/platform_frame_source.dart';
import '../../services/video_frame_service.dart';
import '../consent/consent_controller.dart';
import '../consent/emotion_consent_sheets.dart';
import '../journal/emotion_reading_card.dart' show EmotionReadingCard;
import 'face_hint.dart';
import 'self_view.dart';

/// Visual palette and reactive effect style driven by the currently detected expression.
enum _EmotionEffectKind {
  idle,
  sunburst,
  starburst,
  raindrops,
  sparks,
  sonar,
  bubbles,
  halo,
}

class _EmotionStageTheme {
  const _EmotionStageTheme({
    required this.keyName,
    required this.pageTint,
    required this.glow,
    required this.accent,
    required this.chipBg,
    required this.badgeIcon,
    required this.vibeLine,
    required this.effect,
  });

  final String keyName;
  final Color pageTint;
  final Color glow;
  final Color accent;
  final Color chipBg;
  final IconData badgeIcon;
  final String vibeLine;
  final _EmotionEffectKind effect;

  static const idle = _EmotionStageTheme(
    keyName: 'idle',
    pageTint: Color(0xFFFEFCE8),
    glow: Color(0xFFFFB534),
    accent: Color(0xFFFF8B3D),
    chipBg: Color(0xFFFFF4DC),
    badgeIcon: Icons.face_retouching_natural_rounded,
    vibeLine: 'Strike a pose',
    effect: _EmotionEffectKind.idle,
  );

  static _EmotionStageTheme fromFace(FaceNow? face) {
    if (face == null) return idle;
    final top = face.top(1);
    final dominant = top.isNotEmpty ? top.first.key.toLowerCase() : '';
    final mood = (face.mood ?? '').toLowerCase();

    if (dominant == 'happy' || mood == 'excited or upbeat') {
      return const _EmotionStageTheme(
        keyName: 'happy',
        pageTint: Color(0xFFFFF9E2),
        glow: Color(0xFFFFB534),
        accent: Color(0xFFFF8B3D),
        chipBg: Color(0xFFFFF0C7),
        badgeIcon: Icons.wb_sunny_rounded,
        vibeLine: 'Sunny vibes!',
        effect: _EmotionEffectKind.sunburst,
      );
    }
    if (dominant == 'surprise') {
      return const _EmotionStageTheme(
        keyName: 'surprise',
        pageTint: Color(0xFFF7F2FF),
        glow: Color(0xFFA78BFA),
        accent: Color(0xFF7C3AED),
        chipBg: Color(0xFFEDE4FF),
        badgeIcon: Icons.auto_awesome_rounded,
        vibeLine: 'Whoa, plot twist!',
        effect: _EmotionEffectKind.starburst,
      );
    }
    if (dominant == 'sad' || mood == 'tired or low') {
      return const _EmotionStageTheme(
        keyName: 'sad',
        pageTint: Color(0xFFF0F6FF),
        glow: Color(0xFF60A5FA),
        accent: Color(0xFF3B82F6),
        chipBg: Color(0xFFE0EEFF),
        badgeIcon: Icons.water_drop_rounded,
        vibeLine: 'Soft rainy mood',
        effect: _EmotionEffectKind.raindrops,
      );
    }
    if (dominant == 'angry' || mood == 'tense or upset') {
      return const _EmotionStageTheme(
        keyName: 'angry',
        pageTint: Color(0xFFFFF1EE),
        glow: Color(0xFFFF7F50),
        accent: Color(0xFFE85D3F),
        chipBg: Color(0xFFFFE1D8),
        badgeIcon: Icons.local_fire_department_rounded,
        vibeLine: 'Fiery energy!',
        effect: _EmotionEffectKind.sparks,
      );
    }
    if (dominant == 'fear') {
      return const _EmotionStageTheme(
        keyName: 'fear',
        pageTint: Color(0xFFF2F3FF),
        glow: Color(0xFF818CF8),
        accent: Color(0xFF5B5CE6),
        chipBg: Color(0xFFE4E6FF),
        badgeIcon: Icons.bolt_rounded,
        vibeLine: 'Spooky eyes!',
        effect: _EmotionEffectKind.sonar,
      );
    }
    if (dominant == 'disgust') {
      return const _EmotionStageTheme(
        keyName: 'disgust',
        pageTint: Color(0xFFF3FAE8),
        glow: Color(0xFF84CC16),
        accent: Color(0xFF5A9A14),
        chipBg: Color(0xFFE4F6CB),
        badgeIcon: Icons.bubble_chart_rounded,
        vibeLine: 'Sour lemon face!',
        effect: _EmotionEffectKind.bubbles,
      );
    }
    return const _EmotionStageTheme(
      keyName: 'neutral',
      pageTint: Color(0xFFF3FAF4),
      glow: Color(0xFF34D399),
      accent: Color(0xFF1F9D73),
      chipBg: Color(0xFFDDF5E9),
      badgeIcon: Icons.spa_rounded,
      vibeLine: 'Chill & zen',
      effect: _EmotionEffectKind.halo,
    );
  }
}

/// A just-for-fun page: the person makes faces at the front camera and sees how they read. Frames follow the selected reading mode.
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
  final LocalFaceSession? client;

  /// Replaceable for tests: the camera.
  final FrameSource? frameSource;

  /// The least time between frames sent (about two a second by default).
  final Duration frameGap;

  @override
  State<FacePlaygroundPage> createState() => _FacePlaygroundPageState();
}

class _FacePlaygroundPageState extends State<FacePlaygroundPage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static const _ink = Color(0xFF3A3125);
  static const _soft = Color(0xFF7D6E59);

  late final FrameSource _frames = widget.frameSource ?? PlatformFrameSource();
  final ValueNotifier<Uint8List?> _preview = ValueNotifier<Uint8List?>(null);

  // Finite-duration burst controller so emotion effects animate smoothly when
  // readings arrive without blocking widget tests or burning battery when idle.
  late final AnimationController _effectBurst;

  StreamSubscription<Uint8List>? _sub;
  Animation<double>? _cover;
  DateTime _lastSent = DateTime.fromMillisecondsSinceEpoch(0);
  bool _busy = false;
  bool _running = false;
  LocalFaceSession? _local;
  int _session = 0;
  int _route = 0;
  bool _resumeWanted = false;
  bool _cameraFailed = false;
  bool _unavailable = false;
  bool _noFace = false;
  FaceNow? _face;
  int _burstSeed = 1;

  bool get _consented =>
      widget.consentController.isGranted(ConsentKey.emotionEstimate) &&
      widget.consentController.isGranted(ConsentKey.faceFeatures);

  @override
  void initState() {
    super.initState();
    widget.consentController.addListener(_checkConsent);
    _effectBurst = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );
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

  void _checkConsent() {
    if (!_consented && mounted) {
      unawaited(_stop());
      setState(() {});
    }
  }

  Future<PlaygroundFrame?> _readFrame(Uint8List jpeg) async {
    final local = _local;
    if (local == null) return null;
    final result = await local.process(jpeg);
    return result == null
        ? null
        : PlaygroundFrame(face: result.face, accepted: result.usable);
  }

  Future<void> _start() async {
    if (_running || !_consented || !mounted) {
      return;
    }
    _running = true;
    final session = ++_session;
    _route = EdgePack.instance.generation;
    {
      final local = _local =
          widget.client ??
          LocalFaceSession(() => mounted && _running && _consented);
      final ready = await local.start();
      if (!mounted || session != _session) return;
      if (!ready) {
        unawaited(_stop());
        setState(() => _unavailable = true);
        return;
      }
    }
    final ok = await _frames.start();
    if (session != _session) {
      if (ok && !_running) await _frames.stop();
      return;
    }
    if (!mounted || !ok) {
      unawaited(_stop());
      if (mounted && !ok) setState(() => _cameraFailed = true);

      return;
    }
    _sub = _frames.frames.listen(_onFrame);
    setState(() => _cameraFailed = false);
  }

  Future<void> _stop() async {
    final was = _running;
    _running = false;
    _session++;
    _face = null;
    _preview.value = null;
    final sub = _sub;
    _sub = null;
    final local = _local;
    _local = null;
    if (local != null) unawaited(local.close());
    final cameraStop = was ? _frames.stop() : null;
    await sub?.cancel();
    await cameraStop;
  }

  void _onFrame(Uint8List jpeg) {
    if (!mounted) return;
    if (!_running || !_consented || _route != EdgePack.instance.generation) {
      unawaited(_stop());
      return;
    }
    final session = _session;
    _preview.value = jpeg;
    final now = DateTime.now();
    if (_busy || now.difference(_lastSent) < widget.frameGap) return;
    _lastSent = now;
    _busy = true;
    unawaited(
      _readFrame(jpeg)
          .then((reply) {
            if (!mounted ||
                session != _session ||
                !_consented ||
                _route != EdgePack.instance.generation) {
              return;
            }
            final prevTheme = _EmotionStageTheme.fromFace(_face).keyName;
            final nextFace = reply?.face;
            final nextTheme = _EmotionStageTheme.fromFace(nextFace).keyName;
            setState(() {
              _unavailable = reply == null;
              if (_unavailable) _face = null;
              if (reply != null) {
                _face = nextFace;
                _noFace =
                    nextFace == null && (_local == null || !reply.accepted);
                if (nextFace != null &&
                    (nextTheme != prevTheme || !_effectBurst.isAnimating)) {
                  _burstSeed++;
                  if (!MediaQuery.disableAnimationsOf(context)) {
                    _effectBurst.forward(from: 0);
                  }
                }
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
    widget.consentController.removeListener(_checkConsent);
    unawaited(_stop());
    _effectBurst.dispose();
    _preview.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    final stageTheme = _EmotionStageTheme.fromFace(_face);
    final baseTint = stageTheme.keyName == 'idle'
        ? colors.background
        : Color.lerp(
            colors.background,
            stageTheme.pageTint,
            colors.isTwilight ? 0.55 : 1.0,
          )!;
    return Scaffold(
      backgroundColor: baseTint,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        foregroundColor: colors.ink,
        leadingWidth: 60,
        leading: const Padding(
          padding: EdgeInsets.only(left: 16),
          child: PageBackButton(),
        ),
        title: Text(
          'Face playground',
          style: TextStyle(fontWeight: FontWeight.w800, color: colors.ink),
        ),
        actions: [
          if (_consented && _running)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Center(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 350),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: stageTheme.chipBg,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: stageTheme.glow.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: stageTheme.accent,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'LIVE',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.6,
                          color: stageTheme.accent,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
      body: AnimatedContainer(
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [baseTint, Color.lerp(baseTint, stageTheme.glow, 0.10)!],
          ),
        ),
        child: SafeArea(
          top: false,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(18, 2, 18, 28),
            children: [
              Text(
                'Make a silly face and see how it reads.',
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: colors.mutedInk,
                ),
              ),
              const SizedBox(height: 14),
              if (!_consented)
                _consentPrompt()
              else ...[
                _cameraStage(stageTheme),
                const SizedBox(height: 16),
                _readout(stageTheme),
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
      ),
    );
  }

  Widget _consentPrompt() {
    return Container(
      key: const ValueKey('playground-consent'),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: const Color(0x33E2C185)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Face reading is off. Turn it on to try this.',
            style: TextStyle(
              fontSize: 14.5,
              height: 1.45,
              fontWeight: FontWeight.w700,
              color: _ink,
            ),
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            key: const ValueKey('playground-allow'),
            onPressed: _allow,
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFFF8B3D),
              foregroundColor: Colors.white,
            ),
            icon: const Icon(Icons.face_retouching_natural_rounded, size: 18),
            label: const Text('Allow camera reading'),
          ),
        ],
      ),
    );
  }

  Widget _cameraStage(_EmotionStageTheme theme) {
    final message = _cameraFailed
        ? 'The camera could not be opened.'
        : _unavailable
        ? 'Face reading unavailable. Check the on-device models in Permissions & privacy.'
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final stageWidth = math.min(constraints.maxWidth, 380.0);
            final stageHeight = (stageWidth * 1.18).clamp(320.0, 440.0);
            return Center(
              child: SizedBox(
                width: stageWidth,
                height: stageHeight,
                child: Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.center,
                  children: [
                    // Ambient emotion aura glow behind the mirror frame
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 450),
                      curve: Curves.easeOutCubic,
                      width: stageWidth,
                      height: stageHeight,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(36),
                        boxShadow: [
                          BoxShadow(
                            color: theme.glow.withValues(
                              alpha: _face != null ? 0.36 : 0.18,
                            ),
                            blurRadius: _face != null ? 34 : 18,
                            spreadRadius: _face != null ? 4 : 0,
                            offset: const Offset(0, 10),
                          ),
                        ],
                      ),
                    ),
                    // Large portrait viewfinder with emotion-reactive border
                    AnimatedContainer(
                      key: const ValueKey('playground-stage-frame'),
                      duration: const Duration(milliseconds: 400),
                      curve: Curves.easeOutCubic,
                      width: stageWidth,
                      height: stageHeight,
                      padding: const EdgeInsets.all(4.5),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(36),
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            theme.glow,
                            theme.accent,
                            theme.glow.withValues(alpha: 0.75),
                          ],
                        ),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(31.5),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Container(
                              color: const Color(0xFFFFE9C4),
                              child: SelfView(
                                source: _frames,
                                active: _running,
                                fallbackListenable: _preview,
                                fallbackKey: const ValueKey(
                                  'playground-preview',
                                ),
                                placeholder: Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.face_retouching_natural_rounded,
                                        size: 56,
                                        color: theme.accent,
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        'Warming up camera…',
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                          color: _ink.withValues(alpha: 0.72),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            // Subtle corner viewfinder brackets + emotion-reactive overlay
                            IgnorePointer(
                              child: AnimatedBuilder(
                                animation: _effectBurst,
                                builder: (context, _) => CustomPaint(
                                  key: ValueKey(
                                    'playground-effect-${theme.keyName}',
                                  ),
                                  painter: _EmotionEffectPainter(
                                    effect: theme.effect,
                                    glow: theme.glow,
                                    accent: theme.accent,
                                    progress: _effectBurst.value,
                                    seed: _burstSeed,
                                    hasFace: _face != null,
                                  ),
                                ),
                              ),
                            ),
                            // Playful top-left vibe pill floating inside the mirror
                            Positioned(
                              top: 14,
                              left: 14,
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 280),
                                transitionBuilder: (child, anim) =>
                                    FadeTransition(
                                      opacity: anim,
                                      child: ScaleTransition(
                                        scale: Tween<double>(
                                          begin: 0.9,
                                          end: 1.0,
                                        ).animate(anim),
                                        child: child,
                                      ),
                                    ),
                                child: Container(
                                  key: ValueKey('vibe-${theme.keyName}'),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 7,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.90),
                                    borderRadius: BorderRadius.circular(999),
                                    boxShadow: const [
                                      BoxShadow(
                                        color: Color(0x1F000000),
                                        blurRadius: 10,
                                        offset: Offset(0, 3),
                                      ),
                                    ],
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        theme.badgeIcon,
                                        size: 16,
                                        color: theme.accent,
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        theme.vibeLine,
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w800,
                                          color: _ink,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
        if (message != null) ...[
          const SizedBox(height: 12),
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

  Widget _readout(_EmotionStageTheme theme) {
    final face = _face;
    if (face == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Text(
          _noFace && _running
              ? "Can't see a face yet. Look at the camera."
              : '',
          key: const ValueKey('playground-noface'),
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: _soft,
          ),
        ),
      );
    }
    final top = face.top(2);
    return AnimatedContainer(
      key: const ValueKey('playground-readout'),
      duration: const Duration(milliseconds: 350),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(26),
        border: Border.all(
          color: theme.glow.withValues(alpha: 0.45),
          width: 1.4,
        ),
        boxShadow: [
          BoxShadow(
            color: theme.glow.withValues(alpha: 0.14),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: theme.chipBg,
                  shape: BoxShape.circle,
                ),
                child: Icon(theme.badgeIcon, size: 20, color: theme.accent),
              ),
              const SizedBox(width: 10),
              Text(
                face.word,
                key: const ValueKey('playground-word'),
                style: const TextStyle(
                  fontSize: 32,
                  fontWeight: FontWeight.w900,
                  color: _ink,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            face.hintText,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: _soft,
            ),
          ),
          const SizedBox(height: 14),
          FaceBar(face: face, width: 240, height: 11),
          const SizedBox(height: 6),
          const SizedBox(
            width: 240,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Heavy', style: TextStyle(fontSize: 11, color: _soft)),
                Text('Even', style: TextStyle(fontSize: 11, color: _soft)),
                Text('Light', style: TextStyle(fontSize: 11, color: _soft)),
              ],
            ),
          ),
          if (top.isNotEmpty) ...[
            const SizedBox(height: 14),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final e in top)
                  AnimatedContainer(
                    key: ValueKey('playground-chip-${e.key}'),
                    duration: const Duration(milliseconds: 300),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 13,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: theme.chipBg,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: theme.glow.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Text(
                      '${EmotionReadingCard.plainFeeling(e.key)} '
                      '${(e.value * 100).round()}%',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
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

/// Paints playful, emotion-matched corner brackets and particle/ripple bursts
/// around the edges of the Face Playground viewfinder (never obscuring the face).
class _EmotionEffectPainter extends CustomPainter {
  _EmotionEffectPainter({
    required this.effect,
    required this.glow,
    required this.accent,
    required this.progress,
    required this.seed,
    required this.hasFace,
  });

  final _EmotionEffectKind effect;
  final Color glow;
  final Color accent;
  final double progress;
  final int seed;
  final bool hasFace;

  @override
  void paint(Canvas canvas, Size size) {
    _paintCornerBrackets(canvas, size);
    if (!hasFace || effect == _EmotionEffectKind.idle) return;

    // Gentle fade-in and fade-out across the burst duration; keep subtle ambient
    // edge accents visible at rest (progress == 1.0) so the mood stays expressive.
    final t = progress.clamp(0.0, 1.0);
    final burstAlpha = t < 0.15
        ? (t / 0.15)
        : (t > 0.8 ? (1.0 - (t - 0.8) / 0.2) * 0.65 + 0.35 : 1.0);
    final rng = math.Random(seed * 37);

    switch (effect) {
      case _EmotionEffectKind.sunburst:
        _paintSparkles(canvas, size, rng, t, burstAlpha, starPoints: 4);
      case _EmotionEffectKind.starburst:
        _paintSparkles(canvas, size, rng, t, burstAlpha, starPoints: 5);
        _paintEdgeRing(canvas, size, t, burstAlpha);
      case _EmotionEffectKind.raindrops:
        _paintRaindrops(canvas, size, rng, t, burstAlpha);
      case _EmotionEffectKind.sparks:
        _paintSparks(canvas, size, rng, t, burstAlpha);
      case _EmotionEffectKind.sonar:
        _paintEdgeRing(canvas, size, t, burstAlpha);
        _paintEdgeRing(
          canvas,
          size,
          (t + 0.35).clamp(0.0, 1.0),
          burstAlpha * 0.7,
        );
      case _EmotionEffectKind.bubbles:
        _paintBubbles(canvas, size, rng, t, burstAlpha);
      case _EmotionEffectKind.halo:
        _paintHaloGlow(canvas, size, t, burstAlpha);
      case _EmotionEffectKind.idle:
        break;
    }
  }

  void _paintCornerBrackets(Canvas canvas, Size size) {
    final p = Paint()
      ..color = Colors.white.withValues(alpha: hasFace ? 0.78 : 0.55)
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    const m = 18.0;
    const len = 18.0;
    // Bottom-left, bottom-right, top-right (top-left holds the vibe pill)
    canvas.drawPath(
      Path()
        ..moveTo(size.width - m - len, m)
        ..lineTo(size.width - m, m)
        ..lineTo(size.width - m, m + len),
      p,
    );
    canvas.drawPath(
      Path()
        ..moveTo(m, size.height - m - len)
        ..lineTo(m, size.height - m)
        ..lineTo(m + len, size.height - m),
      p,
    );
    canvas.drawPath(
      Path()
        ..moveTo(size.width - m - len, size.height - m)
        ..lineTo(size.width - m, size.height - m)
        ..lineTo(size.width - m, size.height - m - len),
      p,
    );
  }

  void _paintSparkles(
    Canvas canvas,
    Size size,
    math.Random rng,
    double t,
    double alpha, {
    required int starPoints,
  }) {
    final paint = Paint()..style = PaintingStyle.fill;
    for (var i = 0; i < 12; i++) {
      // Keep particles around the perimeter band so the user's face stays clear
      final side = i % 4;
      final frac = (i / 12.0 + rng.nextDouble() * 0.15) % 1.0;
      double x;
      double y;
      if (side == 0) {
        x = 24 + frac * (size.width - 48);
        y = 28 + rng.nextDouble() * 44 - t * 14;
      } else if (side == 1) {
        x = size.width - 22 - rng.nextDouble() * 34 + t * 8;
        y = 48 + frac * (size.height - 96);
      } else if (side == 2) {
        x = 24 + frac * (size.width - 48);
        y = size.height - 24 - rng.nextDouble() * 42 + t * 8;
      } else {
        x = 22 + rng.nextDouble() * 34 - t * 8;
        y = 66 + frac * (size.height - 110);
      }
      final r =
          (5.0 + rng.nextDouble() * 6.5) *
          (0.65 + 0.35 * math.sin(t * math.pi));
      paint.color = (i.isEven ? glow : Colors.white).withValues(
        alpha: (0.78 * alpha).clamp(0.0, 1.0),
      );
      _drawStar(canvas, Offset(x, y), r, starPoints, paint);
    }
  }

  void _drawStar(Canvas canvas, Offset c, double r, int points, Paint paint) {
    final path = Path();
    final inner = r * 0.42;
    for (var i = 0; i < points * 2; i++) {
      final rad = i.isEven ? r : inner;
      final angle = -math.pi / 2 + (math.pi / points) * i;
      final pt = Offset(
        c.dx + math.cos(angle) * rad,
        c.dy + math.sin(angle) * rad,
      );
      if (i == 0) {
        path.moveTo(pt.dx, pt.dy);
      } else {
        path.lineTo(pt.dx, pt.dy);
      }
    }
    path.close();
    canvas.drawPath(path, paint);
  }

  void _paintRaindrops(
    Canvas canvas,
    Size size,
    math.Random rng,
    double t,
    double alpha,
  ) {
    final paint = Paint()
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 14; i++) {
      final leftBand = i.isEven;
      final x = leftBand
          ? 18 + rng.nextDouble() * 46
          : size.width - 18 - rng.nextDouble() * 46;
      final baseY = rng.nextDouble() * (size.height - 60);
      final y = (baseY + t * 90) % (size.height - 24);
      paint.color = (i % 3 == 0 ? Colors.white : glow).withValues(
        alpha: (0.65 * alpha).clamp(0.0, 1.0),
      );
      canvas.drawLine(Offset(x, y), Offset(x - 3, y + 14), paint);
    }
  }

  void _paintSparks(
    Canvas canvas,
    Size size,
    math.Random rng,
    double t,
    double alpha,
  ) {
    final paint = Paint()..style = PaintingStyle.fill;
    for (var i = 0; i < 14; i++) {
      final x = 20 + rng.nextDouble() * (size.width - 40);
      final isEdge = x < 64 || x > size.width - 64;
      final startY = isEdge
          ? size.height - 20 - rng.nextDouble() * 140
          : size.height - 18 - rng.nextDouble() * 44;
      final y = startY - t * (32 + rng.nextDouble() * 42);
      final r = 3.2 + rng.nextDouble() * 4.5;
      paint.color = (i.isEven ? accent : glow).withValues(
        alpha: (0.78 * alpha).clamp(0.0, 1.0),
      );
      canvas.drawCircle(Offset(x, y), r, paint);
    }
  }

  void _paintBubbles(
    Canvas canvas,
    Size size,
    math.Random rng,
    double t,
    double alpha,
  ) {
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2;
    final fill = Paint()..style = PaintingStyle.fill;
    for (var i = 0; i < 11; i++) {
      final leftBand = i.isEven;
      final x = leftBand
          ? 24 + rng.nextDouble() * 48
          : size.width - 24 - rng.nextDouble() * 48;
      final y =
          size.height - 30 - rng.nextDouble() * (size.height * 0.65) - t * 28;
      final r = 5.5 + rng.nextDouble() * 8.5;
      stroke.color = Colors.white.withValues(
        alpha: (0.78 * alpha).clamp(0.0, 1.0),
      );
      fill.color = glow.withValues(alpha: (0.28 * alpha).clamp(0.0, 1.0));
      canvas.drawCircle(Offset(x, y), r, fill);
      canvas.drawCircle(Offset(x, y), r, stroke);
    }
  }

  void _paintEdgeRing(Canvas canvas, Size size, double t, double alpha) {
    final inset = 8.0 + (1.0 - t) * 14.0;
    final rect = Rect.fromLTWH(
      inset,
      inset,
      size.width - inset * 2,
      size.height - inset * 2,
    );
    final p = Paint()
      ..color = glow.withValues(
        alpha: ((1.0 - t * 0.65) * 0.55 * alpha).clamp(0.0, 1.0),
      )
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.0;
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(26)),
      p,
    );
  }

  void _paintHaloGlow(Canvas canvas, Size size, double t, double alpha) {
    final rect = Rect.fromLTWH(6, 6, size.width - 12, size.height - 12);
    final p = Paint()
      ..color = glow.withValues(alpha: (0.36 * alpha).clamp(0.0, 1.0))
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.0 + math.sin(t * math.pi) * 2.5;
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(28)),
      p,
    );
  }

  @override
  bool shouldRepaint(_EmotionEffectPainter oldDelegate) =>
      oldDelegate.effect != effect ||
      oldDelegate.progress != progress ||
      oldDelegate.seed != seed ||
      oldDelegate.hasFace != hasFace ||
      oldDelegate.glow != glow;
}
