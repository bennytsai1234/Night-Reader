import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_sheet.dart';
import 'package:night_reader/features/reader/features/menu/sheet_measuring.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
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

  // 一輪呼吸 1.6 秒，右邊的呼吸比左邊晚，兩邊都看。一格最多量一列，卡得越久、
  // 量字停得越久：不只看相鄰兩格，每一格都要和從頭沒斷過的一口氣一樣。
  testWidgets('量字的骨架換成內容的骨架時接著同一口呼吸，量多久顏色都不跳', (tester) async {
    useSheetClock(const Duration(milliseconds: 4));
    await pumpLongSheet(tester);
    final skeleton = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.byType(SkeletonShapes),
    );
    final width = tester.view.physicalSize.width / tester.view.devicePixelRatio;
    for (final gap in const [...kSheetFrameGaps, 120, 300]) {
      await tester.tap(find.text('open'));
      await tester.pump();
      List<int>? deepest;
      var measured = 0;
      var after = 0;
      for (var elapsed = 0; after < 4; elapsed += gap) {
        await tester.pump(Duration(milliseconds: gap));
        final reason = '每格 $gap 毫秒，骨架出現後 $elapsed 毫秒';
        expect(skeleton, findsOneWidget, reason: reason);
        find.byType(SheetMeasuring).evaluate().isEmpty ? after++ : measured++;
        // 第一列最左的字與最右的箭頭。
        final marks = skeletonLayoutOf(tester, skeleton).marks;
        final row = marks.where((mark) => mark.top < marks.first.bottom);
        final points = [row.first.center, row.last.center];
        double depth(Offset point, int elapsed) => Skeleton.breathAt(
          elapsed / AppMotion.skeletonBreathCycle.inMilliseconds,
          (point.dx.floor() + 0.5) / width,
          SkeletonBreath.gentleSweep,
        );
        int red(Offset point) =>
            255 - skeletonRed(point.dx.floor(), point.dy.floor());
        // 最深時多深，從骨架出現的那一格換算。
        deepest ??= [
          for (final point in points) (red(point) / depth(point, 0)).round(),
        ];
        for (final (i, point) in points.indexed) {
          expect(
            red(point),
            closeTo(deepest[i] * depth(point, elapsed), 2),
            reason: '$reason${i == 0 ? '左' : '右'}邊的顏色跳了',
          );
        }
      }
      expect(measured, greaterThan(3), reason: '每格 $gap 毫秒時量字沒有停好幾格');
      await waitForSheetContent(tester);
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(200, 5));
      await tester.pumpAndSettle();
    }
  });
}
