import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_sheet.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

import '../../support/opener.dart';
import '../../support/sheet_entrance.dart';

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
}
