import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/later_row.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';
import '../../support/reader_menu.dart';
import '../../support/sheet_edges.dart';

/// 「進階」和「排版」是同一種面板：打開時選單收起、正文不加暗，關掉時選單
/// 回來；從裡面推一整頁時面板先完全收起。
void main() {
  final sheet = find.byType(BottomSheet);

  Future<void> openMenu(WidgetTester tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
    });
    await pumpApp(tester);
    await openReader(tester);
    await tester.tapAt(tester.getCenter(find.byType(Navigator).first));
    await waitForReaderMenu(tester, shown: true);
  }

  ({Color? barrier, Color surface, ShapeBorder? shape}) lookOf(
    WidgetTester tester,
  ) {
    final material = tester
        .widgetList<Material>(
          find.descendant(of: sheet, matching: find.byType(Material)),
        )
        .firstWhere((m) => m.color != null && m.color!.a > 0);
    return (
      barrier: ModalRoute.of(tester.element(sheet))!.barrierColor,
      surface: material.color!,
      shape: material.shape,
    );
  }

  testWidgets('進階的底色、圓角與遮罩和排版一樣，三張卡一頁放得下', (tester) async {
    await openMenu(tester);
    await tester.tap(find.text('排版'));
    await waitForReaderMenu(tester, shown: false);
    await rest(tester);
    final layout = lookOf(tester);
    expectSheetAligned(tester);
    await goBack(tester);
    await waitForReaderMenu(tester, shown: true);
    await rest(tester);

    await openReaderAdvanced(tester);
    await rest(tester);
    expect(readerMenuAt(0), isTrue);
    expect(lookOf(tester), layout);
    expectSheetAligned(tester);
    expect(
      find.descendant(of: sheet, matching: find.byType(GroupedSection)),
      findsNWidgets(3),
    );
    expect(find.text('取消'), findsNothing);
    double pitch(String row, String next) =>
        tester.getCenter(find.text(next)).dy -
        tester.getCenter(find.text(row)).dy;
    // 只有中間那張卡有打勾的列，三張卡的列距照樣一致。
    final checked = pitch('重新分段', '反轉目錄');
    expect(pitch('換源', '單章借源'), moreOrLessEquals(checked));
    expect(pitch('書籍詳情', '閱讀偏好'), moreOrLessEquals(checked));
    final scroll = tester.state<ScrollableState>(
      find.descendant(of: sheet, matching: find.byType(Scrollable)).first,
    );
    expect(scroll.position.maxScrollExtent, 0);
    await tearDownApp(tester);
  });

  for (final gap in [8, 16, 33, 50, 80]) {
    testWidgets('打開進階：不先畫骨架，滑入途中高度不變，每 $gap 毫秒畫一格時露出來的列都有內容', (tester) async {
      await openMenu(tester);
      await tester.tap(find.text('進階'));
      await tester.pump();
      Finder inSheet(Finder matching) =>
          find.descendant(of: sheet, matching: matching);
      final first = tester.getSize(sheet);
      final screen =
          tester.view.physicalSize.height / tester.view.devicePixelRatio;
      // 第一格整個面板還在畫面下緣之外，列隨後才建。
      expect(tester.getRect(sheet).top, greaterThanOrEqualTo(screen));
      final rows = inSheet(find.byType(LaterRow, skipOffstage: false));
      final count = rows.evaluate().length;
      expect(count, greaterThan(6), reason: '面板裡的列都要驗到');
      var shown = 0;
      for (var t = 0; t < 640; t += gap) {
        shown = 0;
        for (final row in rows.evaluate()) {
          final box = row.renderObject! as RenderBox;
          if (box.localToGlobal(Offset.zero).dy >= screen) continue;
          shown++;
          Widget? content;
          row.visitChildren((child) => content = child.widget);
          expect(
            content,
            isNot(isA<SizedBox>()),
            reason: '$t 毫秒時第 $shown 列露出來了，還只佔著高度',
          );
        }
        // 跟得上時，離露出來還有半個面板高最後一列就在；一格隔得久時一次滑出
        // 一大段，改看上面那條：露出來就在。
        if (gap <= 16 &&
            tester.getRect(sheet).top < screen - first.height / 2) {
          expect(inSheet(find.text('全域系統設定')), findsOneWidget);
        }
        expect(inSheet(find.byType(SkeletonShapes)), findsNothing);
        expect(tester.getSize(sheet), first, reason: '$t 毫秒');
        await tester.pump(Duration(milliseconds: gap));
      }
      expect(shown, count, reason: '最後每一列都露出來驗過');
      expect(inSheet(find.text('換源')), findsOneWidget);
      expect(inSheet(find.text('全域系統設定')), findsOneWidget);
      await tearDownApp(tester);
    });
  }

  testWidgets('關閉鈕、返回、點遮罩、往下拉都關得掉，選單跟著回來', (tester) async {
    await openMenu(tester);
    final ways = <String, Future<void> Function()>{
      '關閉鈕': () => tester.tap(find.byTooltip('關閉')),
      '返回': () => goBack(tester),
      '遮罩': () => tester.tapAt(const Offset(200, 40)),
      '往下拉': () =>
          tester.fling(find.text('進階').last, const Offset(0, 500), 1500),
    };
    for (final MapEntry(key: way, value: close) in ways.entries) {
      await openReaderAdvanced(tester);
      await rest(tester);
      expect(readerMenuAt(0), isTrue, reason: way);
      await close();
      await waitForReaderMenu(tester, shown: true);
      await rest(tester);
      expect(sheet, findsNothing, reason: way);
    }
    await tearDownApp(tester);
  });

  testWidgets('進書籍詳情：面板完全收起才推頁，回來選單還在', (tester) async {
    await openMenu(tester);
    await openReaderAdvanced(tester);
    await rest(tester);
    await tester.tap(find.text('書籍詳情'));
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 16));
      if (find.byType(BookDetailPage).evaluate().isEmpty) continue;
      break;
    }
    expect(find.byType(BookDetailPage), findsOneWidget);
    expect(sheet, findsNothing, reason: '面板還沒收完就推頁');
    expect(readerMenuAt(0), isTrue);
    await rest(tester);
    await goBack(tester);
    await waitForReaderMenu(tester, shown: true);
    await tearDownApp(tester);
  });

  testWidgets('在閱讀器裡做完的動作：選單留在收起', (tester) async {
    await openMenu(tester);
    await openReaderAdvanced(tester);
    await rest(tester);
    await tester.tap(find.text('重新分段'));
    // 寫資料庫、重載正文要真實時間，機器忙時比假時鐘慢。
    final done = find.text('已打開重新分段');
    for (var i = 0; i < 200 && done.evaluate().isEmpty; i++) {
      await settleRound(tester, i);
    }
    expect(done, findsOneWidget);
    expect(sheet, findsNothing);
    expect(readerMenuAt(0), isTrue);
    await openMenuAgain(tester);
    await openReaderAdvanced(tester);
    await rest(tester);
    expect(
      tester
          .widget<GroupedCheckRow>(find.widgetWithText(GroupedCheckRow, '重新分段'))
          .selected,
      isTrue,
    );
    await tearDownApp(tester);
  });
}

Future<void> openMenuAgain(WidgetTester tester) async {
  await tester.tapAt(tester.getCenter(find.byType(Navigator).first));
  await waitForReaderMenu(tester, shown: true);
  await rest(tester);
}
