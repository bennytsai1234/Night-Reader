import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/number_stepper_row.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

/// 系統開「移除動畫」，測試結束時恢復。
void removeAnimations(WidgetTester tester) {
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
}

/// 「移除動畫」時剛點下去打開閱讀器面板 [label]，還沒畫下一格時呼叫：滑入只剩
/// 十幾毫秒，下一格就整個露出來。那一格照樣只畫骨架、一列都還沒建，之後才換成
/// 內容；不能一格建完整個面板。
Future<void> expectSkeletonWithoutMotion(
  WidgetTester tester,
  String label, {
  required int gap,
}) async {
  Finder inSheet(Type type) => find.descendant(
    of: find.byType(BottomSheet),
    matching: find.byType(type),
  );
  final reason = '$label 移除動畫、每格 $gap 毫秒';
  await tester.pump();
  await tester.pump(Duration(milliseconds: gap));
  expect(inSheet(SkeletonShapes), findsOneWidget, reason: '$reason，露出來時沒有骨架');
  expect(
    inSheet(GroupedSection).evaluate().length +
        inSheet(NumberStepperRow).evaluate().length,
    0,
    reason: '$reason，露出來那一格就建了內容',
  );
  for (
    var i = 0;
    i < 100 && inSheet(SkeletonShapes).evaluate().isNotEmpty;
    i++
  ) {
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(inSheet(SkeletonShapes), findsNothing, reason: '$reason，骨架一直沒換完');
  expect(inSheet(GroupedSection), findsWidgets, reason: '$reason，換完沒有內容');
}
