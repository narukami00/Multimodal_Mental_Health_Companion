import 'package:flutter/material.dart';
import '../theme/solace_palette.dart';

/// A flat, initially closed section for optional explanations.
class DetailDisclosure extends StatefulWidget {
  const DetailDisclosure({
    required this.title,
    required this.child,
    this.status,
    super.key,
  });
  final String title;
  final Widget? status;
  final Widget child;

  @override
  State<DetailDisclosure> createState() => _DetailDisclosureState();
}

class _DetailDisclosureState extends State<DetailDisclosure> {
  bool expanded = false;

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Divider(height: 1, color: colors.border),
        Semantics(
          button: true,
          expanded: expanded,
          child: InkWell(
            onTap: () => setState(() => expanded = !expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Row(
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 3,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          widget.title,
                          style: TextStyle(
                            color: colors.ink,
                            fontWeight: FontWeight.w700,
                            fontSize: 16,
                          ),
                        ),
                        if (widget.status != null) widget.status!,
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    expanded ? Icons.remove : Icons.add,
                    color: colors.bannerInk,
                  ),
                ],
              ),
            ),
          ),
        ),
        AnimatedSize(
          alignment: Alignment.topCenter,
          curve: Curves.easeOutCubic,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 220),
          child: expanded
              ? Padding(
                  padding: const EdgeInsets.only(bottom: 18),
                  child: widget.child,
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}
