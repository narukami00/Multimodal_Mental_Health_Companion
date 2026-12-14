import 'package:flutter/material.dart';

import '../../core/theme/solace_palette.dart';
import 'insight_banner.dart';

class MomentsSkyCard extends StatelessWidget {
  const MomentsSkyCard({
    required this.count,
    required this.onAdd,
    this.onTalk,
    super.key,
  });
  final int count;
  final VoidCallback onAdd;
  final VoidCallback? onTalk;

  @override
  Widget build(BuildContext context) {
    final palette = SolaceColors.from(context);
    final title = switch (count) {
      0 => 'Your first star is waiting',
      1 => 'One moment kept',
      _ => '$count moments kept',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InsightBanner(
          key: const ValueKey('moments-sky'),
          tone: InsightTone.moments,
          label: 'Saved moments',
          title: title,
        ),
        OverflowBar(
          alignment: MainAxisAlignment.spaceEvenly,
          overflowAlignment: OverflowBarAlignment.center,
          spacing: 8,
          children: [
            FilledButton.icon(
              key: const ValueKey('moment-add'),
              onPressed: onAdd,
              style: FilledButton.styleFrom(
                backgroundColor: palette.amber,
                foregroundColor: const Color(0xff392915),
                minimumSize: const Size(0, 48),
              ),
              icon: const Icon(Icons.add),
              label: const Text('Add a moment'),
            ),
            if (onTalk != null)
              TextButton(
                key: const ValueKey('moment-talk'),
                onPressed: onTalk,
                style: TextButton.styleFrom(
                  foregroundColor: palette.ink,
                  minimumSize: const Size(0, 48),
                ),
                child: const Text('Talk with Sol'),
              ),
          ],
        ),
      ],
    );
  }
}
