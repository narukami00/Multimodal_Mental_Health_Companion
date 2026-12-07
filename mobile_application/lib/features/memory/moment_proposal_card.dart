import 'package:flutter/material.dart';

import '../../core/models/consent.dart';
import '../../core/widgets/visual_kit.dart';
import '../consent/consent_controller.dart';
import 'moments_controller.dart';

/// "Want me to remember this?" A gentle question about one good moment the
/// person wrote about, with the exact words shown. Nothing is kept unless they
/// say yes, and saying no deletes it.
class MomentProposalCard extends StatefulWidget {
  const MomentProposalCard({
    required this.controller,
    this.suppressed = _never,
    this.onStopAsking,
    this.consent,
    super.key,
  });

  /// When given, the first time someone keeps a moment they are asked, right
  /// there, whether Sol may be told about the moments they keep. Asked once:
  /// either answer is recorded and the question does not come back.
  final ConsentController? consent;

  final MomentsController controller;

  /// True when the question must not be asked right now, such as while safety
  /// support is active or when the person turned these questions off.
  final bool Function() suppressed;

  /// Turns the questions off. Offered on the card so declining never needs a
  /// trip through settings.
  final VoidCallback? onStopAsking;

  static bool _never() => false;

  @override
  State<MomentProposalCard> createState() => _MomentProposalCardState();
}

class _MomentProposalCardState extends State<MomentProposalCard> {
  final _text = TextEditingController();
  String? _editingId;

  /// Set after a first moment is kept, until the question is answered.
  bool _askingConsent = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Widget _consentStep() {
    Future<void> answer(bool yes) async {
      final ledger = widget.consent!;
      if (yes) {
        await ledger.grant(ConsentKey.memoryMoments);
      } else {
        await ledger.decline(ConsentKey.memoryMoments);
      }
      if (mounted) setState(() => _askingConsent = false);
    }

    return Container(
      key: const ValueKey('moment-consent'),
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: kitLine),
        boxShadow: const [
          BoxShadow(
            color: Color(0x107A5A28),
            blurRadius: 16,
            spreadRadius: -6,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              IconTile(
                icon: Icons.check_circle_rounded,
                color: Color(0xFF4F8A52),
                size: 34,
              ),
              SizedBox(width: 11),
              Expanded(
                child: Text(
                  'Should Sol know about moments you keep?',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    height: 1.25,
                    color: kitInk,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          const Text(
            'Sol would see your latest kept moments, word for word, to gently bring up good things. '
            'Otherwise they stay on this phone.',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              height: 1.45,
              color: Color(0xFF6B5B43),
            ),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ElevatedButton(
                key: const ValueKey('moment-consent-yes'),
                onPressed: () => answer(true),
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(0, 42),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: const Text(
                  'Yes, let Sol know',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
              TextButton(
                key: const ValueKey('moment-consent-no'),
                onPressed: () => answer(false),
                style: TextButton.styleFrom(
                  foregroundColor: const Color(0xFF7B6A55),
                  minimumSize: const Size(0, 42),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                ),
                child: const Text(
                  'Keep them private',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        if (_askingConsent && !widget.suppressed()) return _consentStep();
        final pending = widget.controller.pending;
        if (pending.isEmpty || widget.suppressed()) {
          return const SizedBox.shrink();
        }
        final moment = pending.first;
        final editing = _editingId == moment.id;

        return Container(
          key: const ValueKey('moment-proposal'),
          margin: const EdgeInsets.only(top: 14),
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.94),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: kitLine),
            boxShadow: const [
              BoxShadow(
                color: Color(0x107A5A28),
                blurRadius: 16,
                spreadRadius: -6,
                offset: Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  IconTile(
                    icon: Icons.bookmark_rounded,
                    color: Color(0xFFD98A12),
                    size: 36,
                  ),
                  SizedBox(width: 11),
                  Expanded(
                    child: Text(
                      'Want me to remember this?',
                      style: TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w800,
                        height: 1.25,
                        color: kitInk,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (editing)
                TextField(
                  key: const ValueKey('moment-edit-field'),
                  controller: _text,
                  maxLines: 3,
                  minLines: 1,
                  maxLength: 140,
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: kitInk,
                  ),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: const Color(0xFFFFF8EC),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                      borderSide: const BorderSide(color: Color(0x33D98A12)),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                      borderSide: const BorderSide(color: Color(0x33D98A12)),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                      borderSide: const BorderSide(
                        color: Color(0xFFFFB534),
                        width: 1.5,
                      ),
                    ),
                  ),
                )
              else
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(15, 12, 15, 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFF5E6),
                    borderRadius: const BorderRadius.only(
                      topLeft: Radius.circular(18),
                      topRight: Radius.circular(18),
                      bottomRight: Radius.circular(18),
                      bottomLeft: Radius.circular(6),
                    ),
                    border: Border.all(color: const Color(0x28FFB534)),
                  ),
                  child: Text(
                    '\u201c${moment.text}\u201d',
                    key: const ValueKey('moment-text'),
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                      height: 1.42,
                      color: kitInk,
                    ),
                  ),
                ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ElevatedButton(
                    key: const ValueKey('moment-yes'),
                    onPressed: () {
                      widget.controller.confirm(
                        moment.id,
                        text: editing ? _text.text : null,
                      );
                      final ledger = widget.consent;
                      setState(() {
                        _editingId = null;
                        // First moment kept and nothing decided yet: ask, in
                        // context, whether Sol may be told about them.
                        _askingConsent =
                            ledger != null &&
                            ledger.statusOf(ConsentKey.memoryMoments) ==
                                ConsentStatus.notAsked;
                      });
                    },
                    style: ElevatedButton.styleFrom(
                      minimumSize: const Size(0, 42),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: Text(
                      editing ? 'Save it' : 'Yes, remember it',
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                  if (!editing)
                    OutlinedButton.icon(
                      key: const ValueKey('moment-edit'),
                      onPressed: () => setState(() {
                        _editingId = moment.id;
                        _text.text = moment.text;
                      }),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 42),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        backgroundColor: const Color(0xFFFFFBF2),
                        foregroundColor: kitInk,
                        side: const BorderSide(color: Color(0x243B2F26)),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      icon: const Icon(Icons.edit_outlined, size: 15),
                      label: const Text(
                        'Change it',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  TextButton(
                    key: const ValueKey('moment-no'),
                    onPressed: () {
                      widget.controller.delete(moment.id);
                      setState(() => _editingId = null);
                    },
                    style: TextButton.styleFrom(
                      foregroundColor: const Color(0xFF7B6A55),
                      minimumSize: const Size(0, 42),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    child: const Text(
                      'Not this',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              if (widget.onStopAsking != null) ...[
                const SizedBox(height: 10),
                const Divider(height: 1, color: kitLine),
                const SizedBox(height: 4),
                TextButton(
                  key: const ValueKey('moment-stop'),
                  onPressed: widget.onStopAsking,
                  style: TextButton.styleFrom(
                    foregroundColor: const Color(0xFF9C8F7F),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 2,
                      vertical: 4,
                    ),
                    minimumSize: const Size(0, 30),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text(
                    'Stop asking me this',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
