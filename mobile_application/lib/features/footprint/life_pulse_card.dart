import 'package:flutter/material.dart';

import '../../core/theme/solace_palette.dart';
import 'life_pulse_controller.dart';

/// Gentle periodic check-in card on Home: asks "Is everything alright? Anything
/// on your mind?" even when no extreme usage anomaly occurred, gathering light
/// consented context for Sol's chats and recommendations.
class LifePulseCard extends StatefulWidget {
  const LifePulseCard({
    required this.controller,
    this.displayName,
    this.onStartChatWithContext,
    super.key,
  });

  final LifePulseController controller;
  final String? displayName;
  final VoidCallback? onStartChatWithContext;

  @override
  State<LifePulseCard> createState() => _LifePulseCardState();
}

class _LifePulseCardState extends State<LifePulseCard> {
  bool _writingNote = false;
  String? _selectedTag;
  final _noteController = TextEditingController();

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  static const _quickOptions = {
    'all_good': 'All good',
    'stressed': 'Busy or stressed',
    'tired': 'Tired',
    'low': 'A bit heavy',
    'relationships': 'People',
    'sleep': 'Sleep',
  };

  Future<void> _submitQuick(String tag) async {
    await widget.controller.answer(moodTag: tag);
  }

  Future<void> _submitWithNote({bool openChat = false}) async {
    final tag = _selectedTag ?? 'custom';
    final note = _noteController.text.trim();
    await widget.controller.answer(
      moodTag: tag,
      note: note.isEmpty ? null : note,
    );
    if (openChat && mounted) {
      widget.onStartChatWithContext?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final prompt = widget.controller.current;
    if (prompt == null) return const SizedBox.shrink();

    final cleanName = widget.displayName?.trim();
    final colors = SolaceColors.from(context);
    final headline = cleanName == null || cleanName.isEmpty
        ? 'How are you today?'
        : 'How are you today, $cleanName?';
    return Container(
      key: const ValueKey('life-pulse-card'),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  headline,
                  style: TextStyle(
                    color: colors.ink,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              PopupMenuButton<String>(
                key: const ValueKey('life-pulse-menu'),
                tooltip: 'About check-ins',
                icon: const Icon(Icons.info_outline),
                onSelected: (_) => widget.controller.setEnabled(false),
                itemBuilder: (_) => const [
                  PopupMenuItem(
                    enabled: false,
                    child: Text(
                      'About every 36 hours. Sol can use your answer only when profile sharing is on.',
                    ),
                  ),
                  PopupMenuItem(
                    value: 'pause',
                    child: Text('Pause these check-ins'),
                  ),
                ],
              ),
            ],
          ),
          if (!_writingNote)
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton(
                  key: const ValueKey('life-pulse-all_good'),
                  onPressed: () => _submitQuick('all_good'),
                  child: const Text('All good'),
                ),
                TextButton(
                  key: const ValueKey('life-pulse-more'),
                  onPressed: () async {
                    final tag = await showModalBottomSheet<String>(
                      context: context,
                      showDragHandle: true,
                      builder: (ctx) => SafeArea(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const Text(
                                'What’s on your mind?',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const Text(
                                'Choose one to save. Sol can use your answer only when profile sharing is on.',
                              ),
                              for (final e in _quickOptions.entries.skip(1))
                                ListTile(
                                  key: ValueKey('life-pulse-${e.key}'),
                                  title: Text(e.value),
                                  onTap: () => Navigator.pop(ctx, e.key),
                                ),
                              TextButton(
                                onPressed: () => Navigator.pop(ctx, 'note'),
                                child: const Text('Add a note instead'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                    if (!mounted ||
                        tag == null ||
                        widget.controller.current?.key != prompt.key) {
                      return;
                    }
                    if (tag == 'note') {
                      setState(() => _writingNote = true);
                    } else {
                      await _submitQuick(tag);
                    }
                  },
                  child: const Text('Something’s up'),
                ),
              ],
            ),
          if (_writingNote) ...[
            DropdownButton<String>(
              key: const ValueKey('life-pulse-topic'),
              isExpanded: true,
              value: _selectedTag ?? 'custom',
              items: [
                const DropdownMenuItem(
                  value: 'custom',
                  child: Text('No topic'),
                ),
                for (final e in _quickOptions.entries)
                  DropdownMenuItem(
                    value: e.key,
                    child: Text(e.value, key: ValueKey('life-pulse-${e.key}')),
                  ),
              ],
              onChanged: (tag) => setState(() => _selectedTag = tag),
            ),
            TextField(
              key: const ValueKey('life-pulse-note-input'),
              controller: _noteController,
              maxLength: 72,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(hintText: 'A note for today'),
            ),
            const Text('Sol can use this note when profile sharing is on.'),
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  key: const ValueKey('life-pulse-save-note'),
                  onPressed: () => _submitWithNote(),
                  child: const Text('Save note'),
                ),
                if (widget.onStartChatWithContext != null)
                  TextButton(
                    key: const ValueKey('life-pulse-chat'),
                    onPressed: () => _submitWithNote(openChat: true),
                    child: const Text('Share & chat with Sol'),
                  ),
              ],
            ),
          ],
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            children: [
              TextButton(
                key: const ValueKey('life-pulse-note-toggle'),
                onPressed: () => setState(() => _writingNote = !_writingNote),
                child: Text(_writingNote ? 'Hide note' : 'Add a note'),
              ),
              TextButton(
                key: const ValueKey('life-pulse-not-now'),
                onPressed: widget.controller.dismiss,
                child: const Text('Not now'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
