import 'package:flutter/material.dart';

import '../../core/theme/solace_palette.dart';
import '../../domain/footprint/pattern_features.dart';
import 'break_prompt_controller.dart';

/// The Today card that asks, once and gently, whether anything is going on when
/// the person's phone patterns have shifted.
///
/// It says what looked different in general terms (never a time, an app or a
/// number), claims no cause, and is complete either way: a theme, "nothing in
/// particular", or "not now" all end it.
class BreakPromptCard extends StatelessWidget {
  const BreakPromptCard({required this.controller, super.key});

  final BreakPromptController controller;

  /// What each family of features is, in plain words that fit a sentence.
  static String _phrase(PatternFamily family) => switch (family) {
    PatternFamily.screen => 'your screen time',
    PatternFamily.rhythm => 'your daily routine',
    PatternFamily.apps => 'your mix of apps',
    PatternFamily.mood => 'your recent moods',
  };

  /// The themes as a person would say them.
  static String themeLabel(String theme) => switch (theme) {
    'work' => 'Work',
    'relationships' => 'People',
    'sleep' => 'Sleep',
    'health' => 'Health',
    'home' => 'Home',
    'money' => 'Money',
    _ => theme.isEmpty ? theme : theme[0].toUpperCase() + theme.substring(1),
  };

  /// "a", "a and b", or "a, b and c", in a stable order.
  static String _join(List<String> parts) {
    if (parts.length <= 1) return parts.join();
    return '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';
  }

  @override
  Widget build(BuildContext context) {
    final prompt = controller.current;
    if (prompt == null) return const SizedBox.shrink();

    final families = prompt.context.shift.families.toList()
      ..sort((a, b) => a.index.compareTo(b.index));
    final what = _join([for (final f in families) _phrase(f)]);

    final colors = SolaceColors.from(context);
    return Container(
      key: const ValueKey('break-prompt'),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Anything changed lately?',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
              ),
              IconButton(
                key: const ValueKey('break-why'),
                tooltip: 'Why this question?',
                icon: const Icon(Icons.info_outline),
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  showDragHandle: true,
                  builder: (_) => const SafeArea(
                    child: SingleChildScrollView(
                      padding: EdgeInsets.all(20),
                      child: Text(
                        'Several patterns changed compared with your own recent weeks. Only you know why. We ask at most once a week. Turn these questions off in My phone patterns.',
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          Text(
            'We noticed a change in $what.',
            key: const ValueKey('break-prompt-body'),
            style: TextStyle(color: colors.mutedInk, height: 1.5),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton(
                key: const ValueKey('break-choose'),
                child: const Text('Choose a topic'),
                onPressed: () async {
                  final selected = await showModalBottomSheet<String>(
                    context: context,
                    showDragHandle: true,
                    builder: (ctx) => SafeArea(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 8,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text(
                              'What’s been different?',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            for (final theme in prompt.context.promptThemes)
                              ListTile(
                                key: ValueKey('break-theme-$theme'),
                                title: Text(themeLabel(theme)),
                                onTap: () => Navigator.pop(ctx, theme),
                              ),
                          ],
                        ),
                      ),
                    ),
                  );
                  if (context.mounted &&
                      selected != null &&
                      controller.current?.key == prompt.key) {
                    await controller.answer(selected);
                  }
                },
              ),
              TextButton(
                key: const ValueKey('break-nothing'),
                onPressed: () => controller.answer(null),
                child: const Text('Nothing in particular'),
              ),
            ],
          ),
          TextButton(
            key: const ValueKey('break-not-now'),
            onPressed: controller.dismiss,
            child: const Text('Not now'),
          ),
        ],
      ),
    );
  }
}
