import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/menu/sheet_measuring.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/number_stepper_row.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

import 'skeleton_match.dart';

/// 手機順與忙的時候一格隔多久（毫秒）：120 Hz、60 Hz、掉一格、掉兩格。
const kSheetFrameGaps = [8, 16, 33, 50];

/// 面板量字用的時鐘換成測試給的：每看一次時間走 [perRow]，等於每量一列花
/// [perRow]。結果不跟著機器快慢變；[Duration.zero] 是看不到的那一格就全部量完。
void useSheetClock(Duration perRow) {
  SheetMeasuring.startClock = () {
    var elapsed = -perRow;
    return () => elapsed += perRow;
  };
  addTearDown(() => SheetMeasuring.startClock = SheetMeasuring.stopwatchClock);
}

/// 剛點下去打開閱讀器面板 [label]，還沒畫下一格時呼叫：看不到的那一格只建頁首，
/// 之後每格隔 [gap] 毫秒。露出來的每一格骨架或內容都鋪到面板底、高度從頭到尾
/// 不變；字還沒量完時，露出來的範圍裡骨架已經和量完後一塊不差，沒有空的卡片。
/// 交回面板高度，與露出來之後量字用了幾格。
Future<({double height, int measuring})> expectCoveredEntrance(
  WidgetTester tester,
  String label, {
  required int gap,
}) async {
  final sheet = find.byType(BottomSheet);
  final measuring = find.byType(SheetMeasuring);
  final body = find.descendant(
    of: sheet,
    matching: find.byWidgetPredicate(
      (widget) => widget is SheetMeasuring || widget is GroupedSheetContent,
    ),
  );
  final skeleton = find.descendant(
    of: body,
    matching: find.byType(SkeletonShapes),
  );
  final bottom = tester.view.physicalSize.height / tester.view.devicePixelRatio;

  /// 骨架畫的每一塊字與圖示，位置從面板上緣算起。
  List<Rect> marks() {
    final top = tester.getRect(sheet).topLeft;
    return [
      for (final mark in skeletonLayoutOf(tester, skeleton).marks)
        mark.shift(-top),
    ];
  }

  await tester.pump();
  expect(
    tester.getRect(sheet).top,
    moreOrLessEquals(bottom),
    reason: '$label 點下去那一格就露出來了',
  );
  final heights = <double>{};
  final partial = <({double shown, List<Rect> marks})>[];
  List<Rect>? whole;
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
    if (measuring.evaluate().isNotEmpty) {
      partial.add((shown: bottom - tester.getRect(sheet).top, marks: marks()));
    } else if (skeleton.evaluate().isNotEmpty) {
      whole ??= marks();
    }
  }
  expect(heights, hasLength(1), reason: '$label 每格 $gap 毫秒時高度變了');
  if (partial.isNotEmpty) {
    expect(whole, isNotNull, reason: '$label 每格 $gap 毫秒，量完就一格建完整個內容');
  }
  // 面板停在小數的位置上時，減回來會差一點點。
  bool near(Rect a, Rect b) =>
      (a.topLeft - b.topLeft).distance < 0.5 &&
      (a.bottomRight - b.bottomRight).distance < 0.5;
  for (final (i, frame) in partial.indexed) {
    List<Rect> missing(List<Rect> marks, {required List<Rect> from}) => [
      for (final mark in marks)
        if (mark.top < frame.shown && !from.any((other) => near(mark, other)))
          mark,
    ];
    final reason = '$label 每格 $gap 毫秒，露出來的第 ${i + 1} 格';
    expect(missing(whole!, from: frame.marks), isEmpty, reason: '$reason有空的卡片');
    expect(missing(frame.marks, from: whole), isEmpty, reason: '$reason多畫了別的');
  }
  return (height: heights.single, measuring: partial.length);
}

/// 系統開「移除動畫」，測試結束時恢復。
void removeAnimations(WidgetTester tester) {
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
}

/// 剛點下去打開閱讀器面板 [label]，還沒畫下一格時呼叫。露出來的第一格滑入就
/// 播完了（系統開「移除動畫」、或 [gap] 毫秒比滑入還久）時，那一格照樣只畫
/// 骨架、一列都還沒建，內容之後在骨架底下一格一格建好才換上；不能一格建完
/// 整個面板。
Future<void> expectSkeletonAfterSlide(
  WidgetTester tester,
  String label, {
  required int gap,
}) async {
  Finder inSheet(Type type) => find.descendant(
    of: find.byType(BottomSheet),
    matching: find.byType(type),
  );
  final skeleton = inSheet(SkeletonShapes);
  bool built() =>
      inSheet(GroupedSection).evaluate().isNotEmpty ||
      inSheet(NumberStepperRow).evaluate().isNotEmpty;
  final reason = '$label 每格 $gap 毫秒';
  await tester.pump();
  await tester.pump(Duration(milliseconds: gap));
  expect(skeleton, findsOneWidget, reason: '$reason，露出來時沒有骨架');
  expect(built(), isFalse, reason: '$reason，露出來那一格就建了內容');
  for (var i = 0; i < 100 && !built(); i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(built(), isTrue, reason: '$reason，一直沒有內容');
  expect(skeleton, findsOneWidget, reason: '$reason，內容不是在骨架底下建的');
  final rows = find.descendant(
    of: find.byType(BottomSheet),
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is GroupedRow ||
          widget is GroupedContent ||
          widget is GroupedCheckRow ||
          widget is GroupedSwitchRow ||
          widget is GroupedTextFieldRow,
      skipOffstage: false,
    ),
    skipOffstage: false,
  );
  final counts = [0, rows.evaluate().length];
  for (var i = 0; i < 100 && skeleton.evaluate().isNotEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    counts.add(rows.evaluate().length);
  }
  expect(skeleton, findsNothing, reason: '$reason，骨架一直沒換完');
  final most = [
    for (var i = 1; i < counts.length; i++) counts[i] - counts[i - 1],
  ].reduce(math.max);
  expect(
    most,
    lessThan(counts.last / 2),
    reason: '$reason，列沒有分格建：各格建好的列數 $counts',
  );
}

/// 等打開的面板換完骨架：格與格隔得久時，滑到位後內容還在骨架底下一列列建。
Future<void> waitForSheetContent(WidgetTester tester) async {
  final skeleton = find.descendant(
    of: find.byType(BottomSheet),
    matching: find.byType(SkeletonShapes),
  );
  for (var i = 0; i < 100 && skeleton.evaluate().isNotEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(skeleton, findsNothing, reason: '面板的骨架一直沒換完');
}
