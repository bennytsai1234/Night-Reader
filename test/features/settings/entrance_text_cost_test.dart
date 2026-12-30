import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

/// 第一次進設定頁，骨架要排一整頁的字：分到新頁還沒畫出來的第一幀、停在起點看
/// 不到的第二幀與開始動的第三幀，哪一幀都不超過 30 段（ADR 0037 策略一）。
void main() {
  testWidgets('進閱讀偏好、外觀與主題：骨架的字分三幀排，看得到時已經完整', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary(withContent: false);
    });
    await pumpApp(tester);
    await tester.tap(find.text('我的').first);
    await settle(tester);

    for (final page in ['外觀與主題', '閱讀偏好']) {
      GroupedItemShape.forgetParagraphs();
      await tester.tap(find.text(page));
      final laid = <int>[];
      final shapes = <int>[];
      for (var i = 0; i < 6; i++) {
        final before = GroupedItemShape.paragraphsLaidOut;
        await tester.pump(const Duration(milliseconds: 8));
        laid.add(GroupedItemShape.paragraphsLaidOut - before);
        final skeleton = tester.widgetList<GroupedListSkeleton>(
          find.byType(GroupedListSkeleton, skipOffstage: false),
        );
        shapes.add(
          skeleton.isEmpty
              ? -1
              : skeleton.last.shapes.fold(0, (n, s) => n + s.marks.length),
        );
      }
      debugPrint('$page 每幀排的字 $laid 骨架塊數 $shapes');
      expect(laid.reduce((a, b) => a + b), greaterThan(32));
      expect(laid, everyElement(lessThan(30)), reason: page);
      expect(laid.skip(3), everyElement(0));
      expect(shapes[2], greaterThan(0));
      expect(shapes.skip(2).toSet(), hasLength(1), reason: '看得到的骨架都是完整的');
      await settle(tester);
      Navigator.of(tester.element(find.text(page).last)).pop();
      await settle(tester);
    }
    await tearDownApp(tester);
  });
}
