import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/features/reader/screen/drawer_row_pace.dart';
import 'package:night_reader/features/reader/screen/reader_chapters_drawer.dart';
import 'package:night_reader/features/reader/screen/reader_side_panel.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

import '../../support/screen.dart';

/// 打開目錄時，目錄、書籤與標註的列分格建，不擠在點下去那一格；滑出途中
/// 不建任何一列（ADR 0037）。
void main() {
  late ReaderSidePanelController panel;
  late ValueNotifier<int> current;
  late ValueNotifier<List<Bookmark>> bookmarks;
  late ValueNotifier<List<Highlight>> highlights;

  final rows = find.byType(GroupedRow, skipOffstage: false);

  /// 書籤與標註清單掛上的列，建好的和還空著的都算。
  final mounted = find.byWidgetPredicate(
    (widget) => widget is PacedDrawerRow && widget.list > 0,
    skipOffstage: false,
  );
  Finder shown(String text) => find.text(text);

  Future<void> pump(WidgetTester tester) async {
    useScreen(tester, const Size(393 * 3, 852 * 3), 3);
    panel = ReaderSidePanelController();
    current = ValueNotifier(100);
    bookmarks = ValueNotifier([
      for (var i = 0; i < 60; i++)
        Bookmark(id: i, bookName: '雨城', chapterIndex: i, excerpt: '書籤$i'),
    ]);
    highlights = ValueNotifier([
      for (var i = 0; i < 60; i++)
        Highlight(id: i, bookName: '雨城', chapterIndex: i, quote: '標註$i'),
    ]);
    addTearDown(panel.dispose);
    addTearDown(current.dispose);
    addTearDown(bookmarks.dispose);
    addTearDown(highlights.dispose);
    final chapters = [
      for (var i = 0; i < 300; i++) BookChapter(url: '/c/$i', title: '章$i'),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderSidePanel(
          controller: panel,
          panel: ReaderChaptersDrawer(
            shown: panel.shown,
            settled: panel.settled,
            onPreparing: panel.waitFor,
            chapters: chapters,
            currentChapter: current,
            titleFor: (index) => chapters[index].title,
            onChapterTap: (_) {},
            bookmarks: bookmarks,
            highlights: highlights,
          ),
          child: const ColoredBox(color: Colors.white),
        ),
      ),
    );
  }

  double left(WidgetTester tester) => tester.getTopLeft(find.byType(Drawer)).dx;

  /// 打開並逐格看：每一格多建幾列、滑出時已經有哪些列。交回滑到位後建完
  /// 看不到的列時一共幾列。
  Future<void> openAndWatch(WidgetTester tester, {required int at}) async {
    panel.open();
    var before = 0;
    var mountedBefore = 0;
    var moving = false;
    var still = 0;
    double? last;
    for (var frame = 0; still < 60; frame++) {
      expect(frame, lessThan(400), reason: '面板一直沒停下來');
      // 準備那一格很重時停一下才滑，計時器照測試的時鐘走。
      await tester.pump(const Duration(milliseconds: 8));
      final now = rows.evaluate().length;
      final atRest = moving && left(tester) == last;
      expect(
        now - before,
        lessThanOrEqualTo(atRest ? 1 : 2),
        reason: '第 $frame 格',
      );
      // 空著的列也不能一口氣掛上整頁。
      final marks = mounted.evaluate().length;
      expect(marks - mountedBefore, lessThanOrEqualTo(4), reason: '第 $frame 格');
      mountedBefore = marks;
      final x = left(tester);
      if (last != null && x != last) {
        if (!moving) {
          moving = true;
          for (var row = at - 5; row <= at + 5; row++) {
            expect(shown('章$row'), findsOneWidget, reason: '滑出時還沒建好');
          }
        } else {
          expect(now, before, reason: '第 $frame 格還在滑就建了列');
        }
        still = 0;
      } else {
        still++;
      }
      last = x;
      before = now;
    }
    expect(moving, isTrue);
    expect(left(tester), 0);
  }

  testWidgets('看得到的一格最多建兩列、都建好才滑出；書籤與標註停下後一格建一列', (tester) async {
    await pump(tester);
    await openAndWatch(tester, at: 100);
    // 看不到的分頁也已經建好，切過去不必再建。
    final built = rows.evaluate().length;
    expect(find.text('書籤0', skipOffstage: false), findsOneWidget);
    expect(find.text('標註0', skipOffstage: false), findsOneWidget);
    // 字也已經畫過一次，切過去那一格不必整頁從頭畫；現在看到的只有目錄。
    for (final text in ['書籤0', '標註0', '書籤9', '標註9']) {
      final row = find.ancestor(
        of: find.text(text, skipOffstage: false),
        matching: find.byType(RepaintBoundary, skipOffstage: false),
      );
      expect(
        tester.renderObject(row.first).debugNeedsPaint,
        isFalse,
        reason: '$text 還沒畫過',
      );
    }
    expect(find.text('書籤0').hitTestable(), findsNothing);
    await tester.tap(find.text('書籤'));
    await tester.pump();
    expect(rows.evaluate().length, built);
    await tester.pumpAndSettle();

    // 再打開一次也一樣，照那時讀到的章。
    panel.close();
    await tester.pumpAndSettle();
    current.value = 200;
    await openAndWatch(tester, at: 200);
  });

  testWidgets('輪到標註清單掛上那一格，已經掛好的書籤清單不重建', (tester) async {
    await pump(tester);
    panel.open();
    int marks(int list) => find
        .byWidgetPredicate(
          (widget) => widget is PacedDrawerRow && widget.list == list,
          skipOffstage: false,
        )
        .evaluate()
        .length;
    for (var frame = 0; marks(1) == 0; frame++) {
      expect(frame, lessThan(400), reason: '書籤清單一直沒掛上');
      await tester.pump(const Duration(milliseconds: 8));
    }
    var rebuilt = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      final widget = element.widget;
      if (widget is PacedDrawerRow && widget.list == 1) {
        if (element.renderObject?.attached ?? false) rebuilt++;
      }
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    var perFrame = 0;
    for (var frame = 0; marks(2) == 0; frame++) {
      expect(frame, lessThan(400), reason: '標註清單一直沒掛上');
      rebuilt = 0;
      await tester.pump(const Duration(milliseconds: 8));
      if (rebuilt > perFrame) perFrame = rebuilt;
    }
    debugOnRebuildDirtyWidget = null;
    // 一格照舊補一列，不是整份重來。
    expect(perFrame, lessThanOrEqualTo(1));
  });

  testWidgets('面板收著時加了標註：看不到的清單不重排；再打開是新的', (tester) async {
    await pump(tester);
    await openAndWatch(tester, at: 100);
    panel.close();
    await tester.pumpAndSettle();
    var built = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is GroupedRow || element.widget is ListView) built++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    highlights.value = [
      Highlight(id: 99, bookName: '雨城', chapterIndex: 0, quote: '新的標註'),
      ...highlights.value,
    ];
    await tester.pumpAndSettle();
    debugOnRebuildDirtyWidget = null;
    expect(built, 0);

    await openAndWatch(tester, at: 100);
    await tester.tap(find.text('標註'));
    await tester.pumpAndSettle();
    expect(find.text('新的標註'), findsOneWidget);
  });

  testWidgets('剛滑到位就點書籤：馬上看得到，不留空白', (tester) async {
    await pump(tester);
    panel.open();
    await tester.pump();
    while (!panel.settled.value) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    await tester.tap(find.text('書籤'));
    await tester.pump();
    expect(find.text('書籤0'), findsOneWidget);
    expect(find.text('書籤5'), findsOneWidget);
  });

  testWidgets('剛滑到位就一路快捲：每一格看得到的列都在，不留空白', (tester) async {
    await pump(tester);
    panel.open();
    await tester.pump();
    while (!panel.settled.value) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    final list = tester.state<ScrollableState>(
      find
          .ancestor(of: find.text('章100'), matching: find.byType(Scrollable))
          .first,
    );
    for (var i = 0; i < 6; i++) {
      list.position.jumpTo(list.position.pixels + 1000);
      await tester.pump(const Duration(milliseconds: 8));
      // 滑到位時就掛在畫面邊緣外、還沒輪到的那幾列，捲到後下一格補上。
      if (i == 0) await tester.pump(const Duration(milliseconds: 8));
      final height = tester.getSize(find.byType(ReaderSidePanel)).height;
      final onScreen = [
        for (final element
            in find
                .byWidgetPredicate(
                  (widget) => widget is PacedDrawerRow && widget.list == 0,
                )
                .evaluate())
          if (tester.getRect(find.byWidget(element.widget)) case final rect
              when rect.bottom > 0 && rect.top < height)
            (element.widget as PacedDrawerRow).index,
      ];
      expect(onScreen.length, greaterThan(10));
      for (final row in onScreen) {
        expect(find.text('章$row'), findsOneWidget, reason: '第 $i 次捲動後有空白列');
      }
    }
  });

  testWidgets('還沒滑出就要求收起，再打開照樣完整', (tester) async {
    await pump(tester);
    panel.open();
    await tester.pump();
    panel.close();
    await tester.pump(AppMotion.stillGap);
    expect(panel.isOnScreen, isFalse);
    await openAndWatch(tester, at: 100);
  });
}
