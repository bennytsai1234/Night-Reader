@Tags(['frame_budget'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/number_stepper_row.dart';

import '../support/frame_budget.dart';
import '../support/screenshot.dart';

void main() {
  setUpAll(loadScreenshotFonts);

  testWidgets('數字輸入框淡入', (tester) async {
    setUpScreenshot(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: Center(
            child: NumberStepperRow(
              label: '字號',
              value: 18,
              min: 14,
              max: 40,
              step: 1,
              onChanged: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final warmUp in [true, false]) {
      await tester.tap(find.text('18'));
      var frames = 0;
      final costs = await recordFrames(tester, until: () => ++frames >= 16);
      final field = find.byType(TextField);
      expect(field, findsOneWidget);
      final route = ModalRoute.of(tester.element(field))!;
      expect(route.transitionDuration, AppMotion.menu);
      expect(route.animation!.isCompleted, isTrue);
      expect(tester.widget<TextField>(field).controller!.text, '18');
      if (!warmUp) {
        // ignore: avoid_print
        print(describeFrames('數字輸入框淡入', costs));
      }
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(field, findsNothing);
    }
  });
}
