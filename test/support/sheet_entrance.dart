import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

/// 手機順與忙的時候一格隔多久（毫秒）：120 Hz、60 Hz、掉一格、掉兩格。
const kSheetFrameGaps = [8, 16, 33, 50];

/// 剛點下去打開閱讀器面板 [label]，還沒畫下一格時呼叫：看不到的那一格只建頁首，
/// 之後每格隔 [gap] 毫秒，露出來的每一格骨架或內容都鋪到面板底，高度不變。
Future<void> expectCoveredEntrance(
  WidgetTester tester,
  String label, {
  required int gap,
}) async {
  final sheet = find.byType(BottomSheet);
  final body = find.descendant(
    of: sheet,
    matching: find.byType(GroupedSheetContent),
  );
  final bottom = tester.view.physicalSize.height / tester.view.devicePixelRatio;
  await tester.pump();
  expect(
    tester.getRect(sheet).top,
    moreOrLessEquals(bottom),
    reason: '$label 點下去那一格就露出來了',
  );
  final heights = <double>{};
  for (var elapsed = gap; elapsed < 600 + gap; elapsed += gap) {
    await tester.pump(Duration(milliseconds: gap));
    final reason = '$label 每格 $gap 毫秒，$elapsed 毫秒時';
    expect(body, findsOneWidget, reason: '$reason露出空白');
    expect(
      tester.getRect(body).bottom,
      moreOrLessEquals(tester.getRect(sheet).bottom, epsilon: 0.5),
      reason: '$reason面板底下空了一段',
    );
    heights.add(tester.getSize(sheet).height);
  }
  expect(heights, hasLength(1), reason: '$label 每格 $gap 毫秒時高度變了');
}
