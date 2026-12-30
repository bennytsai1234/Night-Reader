import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_sheet.dart';
import 'package:night_reader/features/reader/features/menu/sheet_measuring.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

import '../../support/opener.dart';
import '../../shared/widgets/skeleton/paint_samples.dart';
import '../../support/sheet_entrance.dart';
import '../../support/skeleton_match.dart';

/// 列比畫面多的面板：高度一開始就確定，只剩「這一格露到哪裡」決定要量幾列。
/// 量字的時鐘由測試給，不跟著機器快慢變。
void main() {
  Future<void> pumpLongSheet(WidgetTester tester) => pumpOpener(
    tester,
    (context) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => ReaderSheetScaffold(
        title: '很多列',
        children: [
          for (var section = 0; section < 3; section++)
            GroupedSection(
              children: [
                for (var row = 0; row < 5; row++)
                  GroupedRow(title: '第 $section 組第 $row 列', onTap: () {}),
              ],
            ),
        ],
      ),
    ),
  );

  for (final perRow in const [0, 1, 2]) {
    testWidgets('列很多、一列量 $perRow 毫秒時，露出來的每一格都沒有空卡片、高度不變', (tester) async {
      useSheetClock(Duration(milliseconds: perRow));
      await pumpLongSheet(tester);
      for (final gap in kSheetFrameGaps) {
        await tester.tap(find.text('open'));
        final entrance = await expectCoveredEntrance(
          tester,
          '一列 $perRow 毫秒',
          gap: gap,
        );
        // 還露不到的列留給後面幾格，不全擠在露出來的第一格。
        if (perRow > 0 && gap == 8) {
          expect(entrance.measuring, greaterThan(1));
        }
        await tester.pumpAndSettle();
        await tester.tapAt(const Offset(200, 5));
        await tester.pumpAndSettle();
      }
    });
  }

  // 滑入 250 毫秒：一格卡得比它久，骨架掛上時已經滑到位。
  for (final perRow in const [0, 2]) {
    testWidgets('一格卡超過滑入的時間、一列量 $perRow 毫秒時，照樣先畫骨架', (tester) async {
      useSheetClock(Duration(milliseconds: perRow));
      await pumpLongSheet(tester);
      await tester.tap(find.text('open'));
      await expectSkeletonAfterSlide(tester, '一列 $perRow 毫秒', gap: 300);
    });
  }

  // 量字那幾格的骨架換成內容自己的骨架時，深淺接得上：一輪呼吸 1.6 秒，相鄰
  // 兩格本來就只差一點點。右邊的呼吸比左邊晚，兩邊都看。
  testWidgets('量字那幾格的骨架也在呼吸，換手時顏色不跳', (tester) async {
    useSheetClock(const Duration(milliseconds: 2));
    await pumpLongSheet(tester);
    final skeleton = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.byType(SkeletonShapes),
    );
    for (final gap in kSheetFrameGaps) {
      await tester.tap(find.text('open'));
      await tester.pump();
      List<int>? last;
      var measured = 0;
      for (var elapsed = gap; elapsed <= 250; elapsed += gap) {
        await tester.pump(Duration(milliseconds: gap));
        final reason = '每格 $gap 毫秒，$elapsed 毫秒時';
        expect(skeleton, findsOneWidget, reason: reason);
        final measuring = find.byType(SheetMeasuring).evaluate().isNotEmpty;
        if (measuring) measured++;
        expect(
          Skeleton.phaseOf(tester.element(skeleton)),
          isNotNull,
          reason: '$reason骨架沒在呼吸',
        );
        // 第一列最左的字與最右的箭頭。
        final marks = skeletonLayoutOf(tester, skeleton).marks;
        final row = marks.where((mark) => mark.top < marks.first.bottom);
        final colors = [
          for (final mark in [row.first, row.last])
            skeletonRed(mark.center.dx.floor(), mark.center.dy.floor()),
        ];
        if (last != null) {
          for (final (i, color) in colors.indexed) {
            expect(color, closeTo(last[i], 3), reason: '$reason顏色跳了');
          }
        }
        last = colors;
      }
      expect(measured, greaterThan(0), reason: '每格 $gap 毫秒時沒有量字的骨架');
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(200, 5));
      await tester.pumpAndSettle();
    }
  });
}
