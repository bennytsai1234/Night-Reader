import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/book_detail/widgets/book_toc_chapter_row.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/lists/grouped_section.dart';

import '../../support/book_detail_fakes.dart';

void main() {
  Finder thumb() => find.bySemanticsLabel('快速捲動目錄');

  /// 玻璃頁首下緣：拖捲軸跳過去的那一列停在這裡。
  double headerBottom(WidgetTester tester) => AppGlass.headerBottomOf(
    MediaQuery.paddingOf(tester.element(find.byType(CustomScrollView))).top,
  );

  /// 蓋著頁首下緣上面一點的那一列（目錄的列序）。
  int rowAtHeader(WidgetTester tester) {
    final line = headerBottom(tester) - 1;
    for (final element in find.byType(GroupedSliceItem).evaluate()) {
      final box = element.renderObject! as RenderBox;
      final top = box.localToGlobal(Offset.zero).dy;
      if (top <= line && line < top + box.size.height) {
        return (element.widget as GroupedSliceItem).index;
      }
    }
    fail('頁首下緣沒有目錄的列');
  }

  /// 目錄相鄰兩列相隔多遠。
  double rowPitch(WidgetTester tester) {
    final rows = find.byType(GroupedSliceItem);
    return tester.getTopLeft(rows.at(1)).dy - tester.getTopLeft(rows.at(0)).dy;
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 200 && tester.binding.hasScheduledFrame; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  testWidgets('目錄一列和閱讀器的目錄一樣高', (tester) async {
    await openDetailAtToc(tester, current: 0);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -1500));
    await settle(tester);
    expect(
      rowPitch(tester),
      closeTo(
        tocRowExtentOf(tester.element(find.byType(CustomScrollView))),
        0.01,
      ),
    );
    // 單行列 48 加下面的分隔線。
    expect(rowPitch(tester), closeTo(48.5, 0.01));
  });

  testWidgets('甩動目錄後接著拖捲軸：一像素一像素往下拖，頁首下的列只往前、'
      '第一下不往回跳', (tester) async {
    await openDetailAtToc(tester, current: 0);
    await tester.fling(
      find.byType(CustomScrollView),
      const Offset(0, -700),
      3000,
    );
    await settle(tester);
    final before = rowAtHeader(tester);

    final gesture = await tester.startGesture(tester.getCenter(thumb()));
    await tester.pump(const Duration(milliseconds: 16));
    final rows = <int>[];
    for (var i = 0; i < 8; i++) {
      await gesture.moveBy(const Offset(0, 1));
      await tester.pump(const Duration(milliseconds: 16));
      rows.add(rowAtHeader(tester));
    }
    await gesture.up();
    await tester.pumpAndSettle();

    expect(rows.first, inInclusiveRange(before, before + 1), reason: '$rows');
    for (var i = 1; i < rows.length; i++) {
      expect(rows[i], greaterThanOrEqualTo(rows[i - 1]), reason: '$rows');
    }
  });

  testWidgets('捲過之後按住捲軸微動：清單停在原處，不退回上次拖到的地方', (tester) async {
    await openDetailAtToc(tester, current: 0);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -1500));
    await settle(tester);

    Future<void> nudge() async {
      final gesture = await tester.startGesture(tester.getCenter(thumb()));
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.moveBy(const Offset(0, 0.2));
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.up();
      await tester.pumpAndSettle();
    }

    // 第一次按下把清單對齊到整列。
    await nudge();
    for (var round = 0; round < 3; round++) {
      // 清單另外捲了幾列（例如甩動），再按住捲軸微動：不動。
      final p = detailPosition(tester);
      p.jumpTo(p.pixels + rowPitch(tester) * (round + 1));
      await tester.pumpAndSettle();
      final offset = p.pixels;
      await nudge();
      expect(detailPosition(tester).pixels, offset, reason: '第 ${round + 1} 輪');
    }
  });

  testWidgets('拖到底捲到最後，拖到頂第一章停在頁首下方', (tester) async {
    await openDetailAtToc(tester, current: 0);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -1500));
    await settle(tester);

    var gesture = await tester.startGesture(tester.getCenter(thumb()));
    await gesture.moveBy(const Offset(0, 2000));
    await tester.pump(const Duration(milliseconds: 16));
    final p = detailPosition(tester);
    expect(p.pixels, p.maxScrollExtent);
    expect(find.text('第300章').hitTestable(), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();

    gesture = await tester.startGesture(tester.getCenter(thumb()));
    await gesture.moveBy(const Offset(0, -2000));
    await tester.pump(const Duration(milliseconds: 16));
    expect(rowAtHeader(tester), 0);
    await gesture.up();
    await tester.pumpAndSettle();
  });
}
