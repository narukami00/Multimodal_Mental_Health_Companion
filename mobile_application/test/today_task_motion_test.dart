import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/features/app_shell/check_in_task_card.dart';
import 'package:solace_mobile/core/theme/app_theme.dart';

const offer = TaskOffer(
  eyebrow: 'An idea for today',
  title: 'Walk outside',
  description: 'A short walk.',
);

Widget home({TaskOffer? task, bool active = true, bool reduce = false}) =>
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduce),
        child: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
                CheckInTaskCard(
                  headline: 'Today',
                  subtitle: 'Check in',
                  ctaLabel: 'Journal',
                  task: task,
                  active: active,
                ),
                const Text('Below'),
              ],
            ),
          ),
        ),
      ),
    );
void main() {
  testWidgets(
    'an offer arriving away from Today reveals on return and closes without a gap',
    (tester) async {
      final panel = find.byKey(const ValueKey('task-reveal'));
      double below() => tester.getTopLeft(find.text('Below')).dy;
      await tester.pumpWidget(home(active: false));
      final closed = below();
      await tester.pumpWidget(home(active: false, task: offer));
      await tester.pump(const Duration(seconds: 1));
      expect(below(), closed);
      await tester.pumpWidget(home(task: offer));
      await tester.pump(const Duration(milliseconds: 210));
      final halfway = below();
      expect(halfway, greaterThan(closed));
      await tester.pump(const Duration(milliseconds: 300));
      final open = below();
      expect(open, greaterThan(halfway));
      expect(tester.widget<Opacity>(panel).opacity, 1);
      await tester.pumpWidget(home());
      await tester.pump(const Duration(milliseconds: 130));
      expect(below(), allOf(greaterThan(closed), lessThan(open)));
      expect(
        find.byKey(const ValueKey('task-decline')).hitTestable(),
        findsNothing,
      );
      await tester.pump(const Duration(milliseconds: 160));
      expect(below(), closed);
      expect(panel, findsNothing);
    },
  );

  testWidgets('reduced motion shows and removes the idea immediately', (
    tester,
  ) async {
    await tester.pumpWidget(home(reduce: true));
    await tester.pumpWidget(home(reduce: true, task: offer));
    expect(
      tester.widget<Opacity>(find.byKey(const ValueKey('task-reveal'))).opacity,
      1,
    );
    await tester.pumpWidget(home(reduce: true));
    expect(find.text('Walk outside'), findsNothing);
  });

  testWidgets('Android navigation honors reduced motion', (tester) async {
    const transition = SolacePageTransition();
    const child = Text('Destination');
    final route = MaterialPageRoute<void>(builder: (_) => child);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Builder(
            builder: (context) => transition.buildTransitions(
              route,
              context,
              const AlwaysStoppedAnimation<double>(.2),
              kAlwaysDismissedAnimation,
              child,
            ),
          ),
        ),
      ),
    );
    expect(find.byWidget(child), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(MediaQuery).last,
        matching: find.byType(ScaleTransition),
      ),
      findsNothing,
    );
  });
}
