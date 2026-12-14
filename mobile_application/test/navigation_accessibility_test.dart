import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/navigation/app_tab.dart';
import 'package:solace_mobile/core/theme/app_theme.dart';
import 'package:solace_mobile/core/theme/solace_palette.dart';
import 'package:solace_mobile/features/app_shell/nav_pill.dart';
import 'package:solace_mobile/features/insights/insight_widgets.dart';

void main() {
  for (final palette in [SolaceColors.warmCream, SolaceColors.softTwilight]) {
    testWidgets('Navigation and section labels in ${palette.background}', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      // testWidgets owns and disposes the default semantics handle.
      AppTab? tapped;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(palette: palette),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 600),
              textScaler: TextScaler.linear(2),
            ),
            child: Scaffold(
              body: Column(
                children: [
                  const InsightLabel('AT A GLANCE'),
                  SolaceNavCapsule(
                    selected: AppTab.insights,
                    onSelect: (tab) => tapped = tab,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(
        tester.widget<Text>(find.text('AT A GLANCE')).style!.color,
        palette.mutedInk,
      );
      for (final tab in AppTab.values) {
        final target = find.bySemanticsLabel(tab.label);
        final size = tester.getSize(target);
        expect(size.shortestSide, greaterThanOrEqualTo(48));
        await tester.tap(target);
        expect(tapped, tab);
      }
    });
  }
}
