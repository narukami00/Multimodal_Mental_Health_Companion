import 'package:flutter/material.dart';

import '../../core/theme/typography.dart';
import '../../core/models/consent.dart';
import '../../core/theme/solace_palette.dart';
import '../consent/consent_controller.dart';
import 'moments_controller.dart';

/// A gentle question about one good moment the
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

    return _paper('moment-consent', [
      const Text(
        'Let Sol see saved moments?',
        style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
      ),
      const SizedBox(height: 8),
      const Text(
        'Your moment is saved on this phone. If you allow sharing, Sol can receive recent saved moments word for word in relevant chats.',
      ),
      Wrap(
        spacing: 8,
        children: [
          TextButton(
            key: const ValueKey('moment-consent-no'),
            onPressed: () => answer(false),
            child: const Text('Keep private'),
          ),
          TextButton(
            key: const ValueKey('moment-consent-yes'),
            onPressed: () => answer(true),
            child: const Text('Allow sharing with Sol'),
          ),
        ],
      ),
    ]);
  }

  Widget _paper(String id, List<Widget> children) => Container(
    key: ValueKey(id),
    margin: const EdgeInsets.only(top: 14),
    padding: const EdgeInsets.fromLTRB(18, 12, 14, 14),
    decoration: BoxDecoration(
      color: SolaceColors.from(context).surface,
      borderRadius: BorderRadius.circular(22),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    ),
  );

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

        return _paper('moment-proposal', [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Keep this moment?',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
              ),
              if (widget.onStopAsking != null)
                PopupMenuButton<String>(
                  key: const ValueKey('moment-menu'),
                  tooltip: 'Moment settings',
                  icon: const Icon(Icons.more_horiz),
                  onSelected: (_) => widget.onStopAsking?.call(),
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      key: ValueKey('moment-stop'),
                      value: 'stop',
                      child: Text('Stop asking me this'),
                    ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (editing)
            TextField(
              key: const ValueKey('moment-edit-field'),
              controller: _text,
              autofocus: true,
              minLines: 2,
              maxLines: 5,
              textCapitalization: TextCapitalization.sentences,
            )
          else
            Text(
              '“${moment.text}”',
              key: const ValueKey('moment-text'),
              style: TextStyle(
                fontFamily: solaceDisplayFamily,
                fontSize: 19,
                height: 1.45,
                color: SolaceColors.from(context).ink,
              ),
            ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton(
                key: const ValueKey('moment-yes'),
                onPressed: () {
                  widget.controller.confirm(
                    moment.id,
                    text: editing ? _text.text : null,
                  );
                  final ledger = widget.consent;
                  setState(() {
                    _editingId = null;
                    _askingConsent =
                        ledger != null &&
                        ledger.statusOf(ConsentKey.memoryMoments) ==
                            ConsentStatus.notAsked;
                  });
                },
                child: Text(editing ? 'Save' : 'Keep'),
              ),
              if (!editing)
                TextButton(
                  key: const ValueKey('moment-edit'),
                  onPressed: () => setState(() {
                    _editingId = moment.id;
                    _text.text = moment.text;
                  }),
                  child: const Text('Edit'),
                ),
              TextButton(
                key: const ValueKey('moment-no'),
                onPressed: () {
                  widget.controller.delete(moment.id);
                  setState(() => _editingId = null);
                },
                child: const Text('Skip'),
              ),
            ],
          ),
        ]);
      },
    );
  }
}
