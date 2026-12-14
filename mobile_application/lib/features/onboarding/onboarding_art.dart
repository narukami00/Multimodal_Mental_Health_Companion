import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../forest/forest_card_scene.dart';

bool get _still {
  try {
    return !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');
  } catch (_) {
    return false;
  }
}

/// The soft rounded frame every onboarding picture sits in, so the new scenes match the older ones.
class _Frame extends StatelessWidget {
  const _Frame({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 190,
      width: double.infinity,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(32),
        boxShadow: const [BoxShadow(color: Color(0x1FB0782A), blurRadius: 24, spreadRadius: -8, offset: Offset(0, 12))],
      ),
      child: RepaintBoundary(child: child),
    );
  }
}

/// The real forest scene from the check-in card, with a young tree that grows while the page settles. The sky is the
/// one for the hour, so the picture matches the light outside.
class OnboardingForestScene extends StatefulWidget {
  const OnboardingForestScene({this.hour, super.key});

  /// Fixes the time of day for previews and tests. Defaults to now.
  final int? hour;

  @override
  State<OnboardingForestScene> createState() => _OnboardingForestSceneState();
}

class _OnboardingForestSceneState extends State<OnboardingForestScene> with SingleTickerProviderStateMixin {
  late final AnimationController _grow = AnimationController(vsync: this, duration: const Duration(milliseconds: 2800));

  @override
  void initState() {
    super.initState();
    if (_still) {
      _grow.value = 1;
    } else {
      _grow.forward();
    }
  }

  @override
  void dispose() {
    _grow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = ForestPalette.forHour(widget.hour ?? DateTime.now().hour);
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduce) _grow.value = 1;
    return _Frame(
      child: AnimatedBuilder(
        animation: _grow,
        builder: (context, _) {
          final t = Curves.easeOutCubic.transform(_grow.value);
          return Stack(
            fit: StackFit.expand,
            children: [
              // The warm card colour the real check-in card has behind the scene.
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: palette.left),
                ),
              ),
              CustomPaint(
                painter: ForestCardPainter(palette: palette, species: 0, stage: 2.4 + 3.6 * t, waterWaiting: false),
              ),
              Positioned(
                left: 20,
                top: 0,
                bottom: 0,
                width: 120,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Check in,', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: palette.text, height: 1.15)),
                    Text('water a tree', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: palette.text, height: 1.15)),
                    const SizedBox(height: 8),
                    DecoratedBox(
                      decoration: BoxDecoration(color: Colors.white.withValues(alpha: .55), borderRadius: BorderRadius.circular(99)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        child: Text('no streaks', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: palette.text)),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
