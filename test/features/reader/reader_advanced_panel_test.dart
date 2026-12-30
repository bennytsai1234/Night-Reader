import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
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

  testWidgets('打開第一格就有換源，不先畫骨架，露出來的列都在，滑入途中高度不變', (tester) async {
    await openMenu(tester);
    await tester.tap(find.text('進階'));
    await tester.pump();
    Finder inSheet(Finder matching) =>
        find.descendant(of: sheet, matching: matching);
    expect(inSheet(find.text('換源')), findsOneWidget);
    final first = tester.getSize(sheet);
    final screen =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    // 第一格整個面板還在畫面下緣之外，最後一列隨後才建；離露出來還有半個面板
    // 高時就要在。
    expect(tester.getRect(sheet).top, greaterThanOrEqualTo(screen));
    for (var i = 0; i < 40; i++) {
      if (tester.getRect(sheet).top < screen - first.height / 2) {
        expect(inSheet(find.text('全域系統設定')), findsOneWidget);
      }
      expect(inSheet(find.byType(SkeletonShapes)), findsNothing);
      expect(tester.getSize(sheet), first, reason: '第 $i 格');
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tearDownApp(tester);
  });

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
