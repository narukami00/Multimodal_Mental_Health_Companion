import 'package:flutter/material.dart';

/// The single back button every pushed page uses: a cream tile with a small
/// amber chevron, the same size everywhere.
class PageBackButton extends StatelessWidget {
  const PageBackButton({super.key, this.onPressed, this.tooltip = 'Back'});

  final VoidCallback? onPressed;

  /// A page opened as its own screen is closed, not backed out of: it calls
  /// itself Close.
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: onPressed ?? () => Navigator.of(context).maybePop(),
      tooltip: tooltip,
      // A bare arrow: no tinted tile behind it.
      icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
      style: IconButton.styleFrom(
        foregroundColor: const Color(0xFF5E4A2A),
        minimumSize: const Size(44, 44),
        maximumSize: const Size(44, 44),
        padding: EdgeInsets.zero,
        alignment: Alignment.centerLeft,
      ),
    );
  }
}
