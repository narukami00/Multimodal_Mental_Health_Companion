import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/widgets/visual_kit.dart';

void main() {
  testWidgets('hero collapses, keeps custom actions and re-expands', (
    tester,
  ) async {
    var closed = false;
    var reset = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HeroPageList(
            children: [
              PageHero(
                title: 'Your rhythm',
                scene: HeroScene.rhythm,
                onBack: () => closed = true,
                backTooltip: 'Close',
                trailing: IconButton(
                  onPressed: () => reset = true,
                  icon: const Icon(Icons.refresh),
                ),
              ),
              const SizedBox(height: 2000),
            ],
          ),
        ),
      ),
    );
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    final back = find.byTooltip('Close');
    final origin = tester.getCenter(back);
    double size() =>
        tester.widget<Text>(find.text('Your rhythm')).style!.fontSize!;
    expect(size(), 28);
    position.jumpTo(75);
    await tester.pump();
    expect(size(), inExclusiveRange(18, 28));
    position.jumpTo(500);
    await tester.pump();
    expect(size(), 18);
    expect(find.text('Last four weeks'), findsNothing);
    expect(tester.getCenter(back), origin);
    await tester.tap(back);
    await tester.tap(find.byIcon(Icons.refresh));
    expect(closed && reset, isTrue);
    position.jumpTo(0);
    await tester.pump();
    expect(size(), 28);
    expect(find.text('Last four weeks'), findsNothing);
  });
}
