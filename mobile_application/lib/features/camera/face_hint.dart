import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/models/face_now.dart';
import '../insights/mood_tab.dart' show moodColors;

/// The colours of heavy, even and light, the same ones the journal reading uses.
const faceHeavyColor = Color(0xFFD9825B);
const faceEvenColor = Color(0xFFFFB534);
const faceLightColor = Color(0xFF8FB083);

const _ink = Color(0xFF3A3125);
const _soft = Color(0xFF8A7A61);

Color _dotColor(FaceNow face) =>
    moodColors[face.internalMood] ?? const Color(0xFFB4ADD6);

/// A small three-part bar, heavy, even and light, each part as wide as its share.
class FaceBar extends StatelessWidget {
  const FaceBar({required this.face, this.width = 42, this.height = 6, super.key});

  final FaceNow face;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final parts = face.heavyEvenLight;
    const colors = [faceHeavyColor, faceEvenColor, faceLightColor];
    return SizedBox(
      width: width,
      height: height,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(height),
        child: Row(
          children: [
            for (var i = 0; i < 3; i++)
              Expanded(
                // A floor keeps a small share visible as a sliver.
                flex: (parts[i] * 100).round() + 6,
                child: ColoredBox(color: colors[i]),
              ),
          ],
        ),
      ),
    );
  }
}

/// The soft live pill over the camera or the call: "Face: a bit tired?" with a mood dot and a small bar.
///
/// Shown only when the person has agreed to face reading ([consented]); never shown otherwise. It is hedged text, not a
/// verdict. It fades out when no new reading has arrived for [staleAfter], and a tap hides it for the rest of this
/// screen's session.
class FaceHint extends StatefulWidget {
  const FaceHint({
    required this.face,
    required this.consented,
    this.staleAfter = const Duration(seconds: 6),
    super.key,
  });

  /// The latest reading, or null when there is none yet.
  final FaceNow? face;

  /// Whether the person agreed to face reading right now.
  final bool consented;

  /// How long a reading stays visible without a newer one.
  final Duration staleAfter;

  @override
  State<FaceHint> createState() => _FaceHintState();
}

class _FaceHintState extends State<FaceHint> {
  FaceNow? _shown;
  bool _fresh = false;
  bool _dismissed = false;
  Timer? _fade;

  @override
  void initState() {
    super.initState();
    _shown = widget.face;
    _fresh = widget.face != null;
    _armFade();
  }

  @override
  void didUpdateWidget(FaceHint old) {
    super.didUpdateWidget(old);
    if (identical(old.face, widget.face)) return;
    setState(() {
      if (widget.face != null) _shown = widget.face;
      _fresh = widget.face != null;
    });
    _armFade();
  }

  /// Fades the reading out when nothing newer arrives within [FaceHint.staleAfter].
  void _armFade() {
    _fade?.cancel();
    if (!_fresh) return;
    _fade = Timer(widget.staleAfter, () {
      if (mounted) setState(() => _fresh = false);
    });
  }

  @override
  void dispose() {
    _fade?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final face = _shown;
    if (!widget.consented || _dismissed || face == null) {
      return const SizedBox.shrink();
    }
    return AnimatedOpacity(
      key: const ValueKey('face-hint-fade'),
      opacity: _fresh ? 1 : 0,
      duration: const Duration(milliseconds: 450),
      curve: Curves.easeOut,
      child: IgnorePointer(
        ignoring: !_fresh,
        child: Semantics(
          button: true,
          label: '${face.hintText} Tap to hide.',
          child: GestureDetector(
            key: const ValueKey('face-hint'),
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _dismissed = true),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.82),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: const Color(0x33E2C185)),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x1F96641E),
                    blurRadius: 12,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _dotColor(face),
                    ),
                  ),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      face.hintText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: _ink,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FaceBar(face: face, width: 30, height: 5),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A compact, always-visible "Face" row for a finished reading: the mood word, a small bar and the
/// colour dot. Used under the journal reading and the conversation breakdown.
class FaceMoodRow extends StatelessWidget {
  const FaceMoodRow({required this.face, super.key});

  final FaceNow face;

  @override
  Widget build(BuildContext context) {
    return Row(
      key: const ValueKey('face-row'),
      children: [
        const SizedBox(
          width: 44,
          child: Text(
            'Face',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
              color: _soft,
            ),
          ),
        ),
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _dotColor(face),
          ),
        ),
        const SizedBox(width: 7),
        Text(
          face.word,
          key: const ValueKey('face-row-word'),
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w800,
            color: _ink,
          ),
        ),
        const SizedBox(width: 10),
        FaceBar(face: face),
      ],
    );
  }
}
