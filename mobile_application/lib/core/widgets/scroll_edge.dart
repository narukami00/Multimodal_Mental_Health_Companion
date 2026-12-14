import 'package:flutter/material.dart';

/// Paints only the top edge on scroll. The list and its children stay mounted.
class ScrollEdge extends StatefulWidget {
  const ScrollEdge({required this.list, required this.edge, super.key});

  final Widget Function(ScrollController controller) list;
  final Widget Function(double offset, VoidCallback toTop) edge;

  @override
  State<ScrollEdge> createState() => _ScrollEdgeState();
}

class _ScrollEdgeState extends State<ScrollEdge> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _toTop() {
    if (!_controller.hasClients) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.jumpTo(0);
    } else {
      _controller.animateTo(
        0,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      widget.list(_controller),
      Positioned(
        top: 0,
        left: 0,
        right: 0,
        child: ListenableBuilder(
          listenable: _controller,
          builder: (_, _) => widget.edge(
            _controller.hasClients ? _controller.offset : 0,
            _toTop,
          ),
        ),
      ),
    ],
  );
}
