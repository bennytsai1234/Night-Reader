import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/features/reader/screen/drawer_row_pace.dart';
import 'package:night_reader/features/reader/screen/reader_chapters_drawer.dart';
import 'package:night_reader/features/reader/screen/reader_side_panel.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/book/chapter_scrollbar.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

import '../../support/screen.dart';

/// 打開目錄時，目錄、書籤與標註的列分格建，不擠在點下去那一格；滑出途中
/// 不建任何一列（ADR 0037）。
void main() {
  late ReaderSidePanelController panel;
  late ValueNotifier<int> current;
  late ValueNotifier<List<Bookmark>> bookmarks;
  late ValueNotifier<List<Highlight>> highlights;
  late ValueNotifier<ThemeData> theme;

  final rows = find.byType(GroupedRow, skipOffstage: false);

  /// 書籤與標註清單掛上的列，建好的和還空著的都算。
  final mounted = find.byWidgetPredicate(
    (widget) => widget is PacedDrawerRow && widget.list > 0,
    skipOffstage: false,
  );
  Finder shown(String text) => find.text(text);

  Future<void> pump(WidgetTester tester, {Key? screen}) async {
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
    theme = ValueNotifier(ThemeData.light());
    addTearDown(theme.dispose);
    addTearDown(panel.dispose);
    addTearDown(current.dispose);
    addTearDown(bookmarks.dispose);
    addTearDown(highlights.dispose);
    final chapters = [
      for (var i = 0; i < 300; i++) BookChapter(url: '/c/$i', title: '章$i'),
    ];
    final home = ReaderSidePanel(
      controller: panel,
      panel: ReaderChaptersDrawer(
        shown: panel.shown,
        settled: panel.settled,
        preparing: panel.preparing,
        onPreparing: panel.waitFor,
        chapters: chapters,
        currentChapter: current,
        titleFor: (index) => chapters[index].title,
        onChapterTap: (_) {},
        bookmarks: bookmarks,
        highlights: highlights,
      ),
      child: const ColoredBox(color: Colors.white),
    );
    await tester.pumpWidget(
      ValueListenableBuilder(
        valueListenable: theme,
        builder: (_, theme, _) => MaterialApp(
          theme: theme,
          themeAnimationStyle: AnimationStyle.noAnimation,
          builder: (_, child) => RepaintBoundary(key: screen, child: child),
          home: home,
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

  /// 畫面上那幾列目錄裡，還空著的是第幾章。
  List<int> blanks(WidgetTester tester) {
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
    return [
      for (final row in onScreen)
        if (shown('章$row').evaluate().isEmpty) row,
    ];
  }

  /// 目錄頂端那一列（右上的搜尋鈕）。
  final header = find.byIcon(Icons.search_rounded, skipOffstage: false);

  /// 手指從左緣把面板拖出來，逐格看：露出來的每一格目錄都是滿的、停在第
  /// [at] 章，書籤與標註等面板停穩才掛上。
  Future<void> dragOut(WidgetTester tester, {required int at}) async {
    final finger = await tester.startGesture(const Offset(5, 400));
    // 按著還沒拖的這幾格，面板整個在左邊外面：列一格最多建兩列，一開始就是目前
    // 這章附近的，不先建別處的又捲走。
    var before = 0;
    Rect? list;
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      expect(left(tester), -tester.getSize(find.byType(Drawer)).width);
      // 頁首不和面板的外框擠在按下的那一格，先留一樣高的位置。
      expect(header, i == 0 ? findsNothing : findsOneWidget, reason: '第 $i 格');
      final area = tester.getRect(find.byType(ChapterScrollbar));
      expect(area, list ??= area, reason: '頁首建好時清單不動');
      final built = [
        for (final row in rows.evaluate())
          int.parse((row.widget as GroupedRow).title.substring(1)),
      ];
      expect(built.length - before, lessThanOrEqualTo(2), reason: '第 $i 格');
      expect(built, everyElement(inInclusiveRange(at - 15, at + 15)));
      before = built.length;
      if (i == 0) expect(blanks(tester).first, inInclusiveRange(at - 15, at));
    }
    expect(before, greaterThan(0));
    var out = 0;
    for (var i = 0; i < 30; i++) {
      await finger.moveBy(const Offset(10, 0));
      await tester.pump(const Duration(milliseconds: 8));
      if (left(tester) <= -tester.getSize(find.byType(Drawer)).width) continue;
      out++;
      expect(blanks(tester), isEmpty, reason: '拖出來的第 $out 格');
      expect(shown('章$at'), findsOneWidget);
      expect(mounted, findsNothing, reason: '還在拖就掛上書籤或標註');
    }
    expect(out, greaterThan(10));
    await finger.up();
    await tester.pump();
    while (!panel.settled.value) {
      expect(mounted, findsNothing, reason: '還在滑就掛上書籤或標註');
      await tester.pump(const Duration(milliseconds: 8));
    }
    await tester.pumpAndSettle();
    expect(find.text('書籤0', skipOffstage: false), findsOneWidget);
    expect(find.text('標註0', skipOffstage: false), findsOneWidget);
  }

  testWidgets('從左緣拖出來：每一格看得到的列都在，第二次也不清回空白', (tester) async {
    await pump(tester);
    await dragOut(tester, at: 100);
    panel.close();
    await tester.pumpAndSettle();
    current.value = 200;
    await dragOut(tester, at: 200);
  });

  for (final together in [false, true]) {
    testWidgets('按下後馬上拖${together ? '（同一格）' : ''}：露出來的第一格，看得到的列就都在', (
      tester,
    ) async {
      await pump(tester);
      for (final at in [100, 200]) {
        current.value = at;
        final finger = await tester.startGesture(const Offset(5, 400));
        // 手機忙時，按下和拖會落在同一格。
        if (!together) await tester.pump(const Duration(milliseconds: 8));
        await finger.moveBy(const Offset(30, 0));
        await finger.moveBy(const Offset(30, 0));
        await tester.pump(const Duration(milliseconds: 8));
        expect(
          left(tester),
          greaterThan(-tester.getSize(find.byType(Drawer)).width),
        );
        expect(blanks(tester), isEmpty);
        expect(header, findsOneWidget);
        expect(shown('章$at'), findsOneWidget);
        await finger.moveBy(const Offset(250, 0));
        await finger.up();
        await tester.pumpAndSettle();
        panel.close();
        await tester.pumpAndSettle();
      }
    });
  }

  // 手機忙時一甩，按下和拖落在同一格，中間沒有別的一格讓清單先回到定位。
  for (final (name, chapter, colour) in [
    ('什麼都沒變', false, false),
    ('換了章', true, false),
    ('換了配色', false, true),
    ('換了章與配色', true, true),
  ]) {
    testWidgets('捲過目錄收起、$name後從左緣一甩：第一格就在目前這章，下一格不動', (tester) async {
      await pump(tester);
      final list = find
          .descendant(
            of: find.byType(ChapterScrollbar),
            matching: find.byType(Scrollable),
          )
          .first;
      var at = 100;
      // 換了之後隔多久才甩，毫秒；null 是同一格。
      for (final wait in [null, 0, 8, 56, 250, 1000]) {
        panel.open();
        await tester.pumpAndSettle();
        while (!panel.settled.value) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.drag(find.text('章$at'), const Offset(0, -900));
        await tester.pumpAndSettle();
        expect(shown('章$at'), findsNothing, reason: '捲走了');
        panel.close();
        await tester.pumpAndSettle();

        if (chapter) current.value = at = at == 100 ? 200 : 100;
        if (colour) {
          theme.value = theme.value.brightness == Brightness.light
              ? ThemeData.dark()
              : ThemeData.light();
        }
        if (wait != null) {
          await tester.pump();
          await tester.pump(Duration(milliseconds: wait));
        }
        final finger = await tester.startGesture(const Offset(5, 400));
        await finger.moveBy(const Offset(60, 0));
        await finger.moveBy(const Offset(60, 0));
        await tester.pump(const Duration(milliseconds: 8));
        expect(
          left(tester),
          greaterThan(-tester.getSize(find.byType(Drawer)).width),
        );
        expect(shown('章$at'), findsOneWidget, reason: '隔 $wait 毫秒');
        expect(blanks(tester), isEmpty, reason: '隔 $wait 毫秒');
        final first = tester.state<ScrollableState>(list).position.pixels;
        await finger.moveBy(const Offset(60, 0));
        await tester.pump(const Duration(milliseconds: 8));
        expect(tester.state<ScrollableState>(list).position.pixels, first);
        await finger.up();
        await tester.pumpAndSettle();
        panel.close();
        await tester.pumpAndSettle();
      }
    });
  }

  testWidgets('只點一下左緣沒有拖：放開後不再建列', (tester) async {
    await pump(tester);
    final finger = await tester.startGesture(const Offset(5, 400));
    await tester.pump(const Duration(milliseconds: 8));
    await tester.pump(const Duration(milliseconds: 8));
    await finger.up();
    await tester.pump(const Duration(milliseconds: 8));
    final built = rows.evaluate().length;
    await tester.pumpAndSettle();
    expect(rows.evaluate().length, built);
    await openAndWatch(tester, at: 100);
  });

  testWidgets('點了目錄還在準備就開始拖：看得到的列當下補完', (tester) async {
    await pump(tester);
    panel.open();
    // 捲到目前這章後才建了幾列。
    for (var i = 0; shown('章100').evaluate().isEmpty; i++) {
      expect(i, lessThan(50));
      await tester.pump(const Duration(milliseconds: 8));
    }
    expect(blanks(tester), isNotEmpty);
    expect(panel.preparing.value, isTrue);
    final finger = await tester.startGesture(const Offset(5, 400));
    await finger.moveBy(const Offset(30, 0));
    await finger.moveBy(const Offset(30, 0));
    await tester.pump(const Duration(milliseconds: 8));
    expect(
      left(tester),
      greaterThan(-tester.getSize(find.byType(Drawer)).width),
    );
    expect(blanks(tester), isEmpty);
    expect(mounted, findsNothing);
    await finger.moveBy(const Offset(250, 0));
    await finger.up();
    await tester.pumpAndSettle();
    expect(left(tester), 0);
    expect(find.text('標註0', skipOffstage: false), findsOneWidget);
  });

  testWidgets('書籤與標註墊在底下準備時按住一章：看得到按下的高亮', (tester) async {
    final screen = GlobalKey();
    await pump(tester, screen: screen);
    panel.open();
    // 書籤已經墊在目錄底下跟著畫。
    for (var i = 0; find.text('書籤0').evaluate().isEmpty; i++) {
      expect(i, lessThan(400));
      await tester.pump(const Duration(milliseconds: 8));
    }
    final row = tester.getRect(
      find.ancestor(of: find.text('章100'), matching: find.byType(GroupedRow)),
    );
    // 列尾的空白處，沒有字也沒有圖示。
    final spot = Offset(row.right - 60, row.center.dy);
    Future<Color> colorAt() async {
      final boundary =
          screen.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      return (await tester.runAsync(() async {
        final image = await boundary.toImage();
        final bytes = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        final at = (spot.dy.round() * image.width + spot.dx.round()) * 4;
        image.dispose();
        return Color.fromARGB(
          bytes.getUint8(at + 3),
          bytes.getUint8(at),
          bytes.getUint8(at + 1),
          bytes.getUint8(at + 2),
        );
      }))!;
    }

    final before = await colorAt();
    final finger = await tester.startGesture(spot);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('書籤0'), findsOneWidget, reason: '還墊在底下');
    expect(await colorAt(), isNot(before));
    await finger.cancel();
    await tester.pumpAndSettle();
  });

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

  // 滑出照時間走、分格照格數走：格距拉長（手機忙）時也不能追不上。
  for (final gap in [8, 16, 33, 50]) {
    testWidgets('每格隔 $gap 毫秒：點開、收起再點開、從左緣拖出，露出來的目錄都沒有空列', (tester) async {
      await pump(tester);
      final step = Duration(milliseconds: gap);
      bool out() =>
          left(tester) > -tester.getSize(find.byType(Drawer)).width &&
          panel.isOnScreen;

      for (final at in [100, 200]) {
        current.value = at;
        panel.open();
        var seen = 0;
        for (var i = 0; !panel.settled.value; i++) {
          expect(i, lessThan(200));
          await tester.pump(step);
          if (!out()) continue;
          seen++;
          expect(blanks(tester), isEmpty, reason: '點開後露出來的第 $seen 格');
        }
        expect(seen, greaterThan(0));
        panel.close();
        await tester.pumpAndSettle();
      }

      current.value = 50;
      final finger = await tester.startGesture(const Offset(5, 400));
      await tester.pump(step);
      for (var i = 0; i < 12; i++) {
        await finger.moveBy(const Offset(25, 0));
        await tester.pump(step);
        if (out()) expect(blanks(tester), isEmpty, reason: '拖的第 $i 格');
      }
      expect(out(), isTrue);
      await finger.up();
      await tester.pumpAndSettle();
      expect(blanks(tester), isEmpty);
    });
  }

  testWidgets('打開時第一格就排在目前這章：頭、中間、最後一章都對，捲動條照樣出現', (tester) async {
    await pump(tester);
    for (final at in [100, 299, 0, 200]) {
      current.value = at;
      panel.open();
      await tester.pump(const Duration(milliseconds: 8));
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is PacedDrawerRow &&
              widget.list == 0 &&
              widget.index == at,
        ),
        findsOneWidget,
        reason: '第一格排的是別處，第 $at 章還沒掛上',
      );
      final list = tester.state<ScrollableState>(
        find
            .descendant(
              of: find.byType(ChapterScrollbar),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      final first = list.position.pixels;
      final row = tester.getSize(find.byType(PacedDrawerRow).first).height;
      final view = list.position.viewportDimension;
      expect(
        first,
        moreOrLessEquals(
          (row * at - (view - row) / 2).clamp(
            0.0,
            list.position.maxScrollExtent,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 8));
      final thumb = tester.widget<AnimatedOpacity>(
        find.descendant(
          of: find.byType(ChapterScrollbar),
          matching: find.byType(AnimatedOpacity),
        ),
      );
      expect(thumb.opacity, 1);
      await tester.pumpAndSettle();
      expect(list.position.pixels, first);
      expect(shown('章$at'), findsOneWidget);
      panel.close();
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
    }
  });

  testWidgets('面板收著時換配色：那一格不重建目錄；馬上打開，露出來就是新配色', (tester) async {
    await pump(tester);
    await openAndWatch(tester, at: 100);
    panel.close();
    await tester.pumpAndSettle();
    expect(rows.evaluate(), isNotEmpty);

    // 配色和選字、游標的顏色一起換，不會一新一舊。
    Brightness seen() {
      final drawer = tester.element(
        find.byType(ReaderChaptersDrawer, skipOffstage: false),
      );
      final theme = Theme.of(drawer);
      final selection = DefaultSelectionStyle.of(drawer);
      final primary = theme.colorScheme.primary;
      expect(selection.cursorColor, primary);
      expect(selection.selectionColor, primary.withValues(alpha: 0.4));
      return theme.brightness;
    }

    var rebuilt = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is ReaderChaptersDrawer ||
          element.widget is GroupedRow) {
        rebuilt++;
      }
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    theme.value = ThemeData.dark();
    await tester.pump();
    expect(rebuilt, 0);
    expect(seen(), Brightness.light);

    // 還沒補換就從左緣拖出來。
    final finger = await tester.startGesture(const Offset(5, 400));
    await finger.moveBy(const Offset(60, 0));
    await tester.pump(const Duration(milliseconds: 8));
    expect(seen(), Brightness.dark);
    expect(blanks(tester), isEmpty);
    await finger.moveBy(const Offset(250, 0));
    await finger.up();
    await tester.pumpAndSettle();
    panel.close();
    await tester.pumpAndSettle();

    // 還沒打開、畫面靜止了：不把整份重換一次顏色，拆掉，下次照第一次那樣
    // 一格建一兩列。
    rebuilt = 0;
    theme.value = ThemeData.light();
    await tester.pump();
    expect(seen(), Brightness.dark);
    await tester.pumpAndSettle(AppMotion.stillGap);
    await tester.pump(AppMotion.stillGap);
    await tester.pump();
    expect(rebuilt, 0);
    expect(
      find.byType(ReaderChaptersDrawer, skipOffstage: false),
      findsNothing,
    );
    debugOnRebuildDirtyWidget = null;
    current.value = 200;
    await dragOut(tester, at: 200);
    expect(seen(), Brightness.light);
  });

  /// 兩張 393 寬的畫面哪一塊不一樣；都一樣是 null。
  Rect? differing(Uint8List a, Uint8List b) {
    if (listEquals(a, b)) return null;
    Rect? area;
    for (var i = 0; i < a.length; i += 4) {
      if (a[i] == b[i] && a[i + 1] == b[i + 1] && a[i + 2] == b[i + 2]) {
        continue;
      }
      final at = Rect.fromLTWH(
        (i ~/ 4 % 393).toDouble(),
        (i ~/ 4 ~/ 393).toDouble(),
        1,
        1,
      );
      area = area?.expandToInclude(at) ?? at;
    }
    return area;
  }

  Future<void> openFully(WidgetTester tester) async {
    panel.open();
    for (var i = 0; !panel.settled.value; i++) {
      expect(i, lessThan(200));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();
  }

  // 圖示鈕、捲動條的拖曳鈕這類元件自己會把顏色漸變過去，不跟著面板補換。
  // 收著時換了配色再打開，露出來的每一格都要和「本來就是這個配色」畫的一樣。
  for (final (name, from, to) in [
    ('淺切深', ThemeData.light, ThemeData.dark),
    ('深切淺', ThemeData.dark, ThemeData.light),
  ]) {
    for (final dragging in [false, true]) {
      testWidgets('$name 之後${dragging ? '從左緣拖出' : '點開'}目錄：露出來的第一格起就全是新配色', (
        tester,
      ) async {
        final screen = GlobalKey();

        /// 看過、捲過一次目錄後收起，配色從 [before] 換成新的，隔 [wait] 毫秒
        /// 再打開；交回露出來的前幾格畫面。
        Future<List<Uint8List>> frames(ThemeData before, int wait) async {
          await tester.pumpWidget(const SizedBox());
          await pump(tester, screen: screen);
          theme.value = before;
          await tester.pump();
          await openFully(tester);
          // 拖曳鈕停下 1.5 秒後才淡出：打開時它還看得到。
          await tester.drag(find.text('章100'), const Offset(0, -60));
          panel.close();
          await tester.pumpAndSettle();
          current.value = 200;
          theme.value = to();
          if (wait > 0) {
            await tester.pump();
            await tester.pump(Duration(milliseconds: wait));
          }

          TestGesture? finger;
          if (dragging) {
            finger = await tester.startGesture(const Offset(5, 400));
            await tester.pump(const Duration(milliseconds: 16));
          } else {
            panel.open();
          }
          final seen = <Uint8List>[];
          for (var i = 0; seen.length < 6; i++) {
            expect(i, lessThan(100), reason: '一直沒露出來');
            await finger?.moveBy(const Offset(40, 0));
            await tester.pump(const Duration(milliseconds: 16));
            if (left(tester) <= -tester.getSize(find.byType(Drawer)).width) {
              continue;
            }
            final boundary =
                screen.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            seen.add(
              (await tester.runAsync(() async {
                final image = await boundary.toImage();
                final bytes = await image.toByteData();
                image.dispose();
                return bytes!.buffer.asUint8List();
              }))!,
            );
          }
          // 右上的圖示鈕與拖曳鈕都在畫面裡，不是比了一片空的。
          expect(find.byIcon(Icons.search_rounded), findsOneWidget);
          expect(find.bySemanticsLabel('快速捲動目錄'), findsOneWidget);
          await finger?.up();
          await tester.pumpAndSettle();
          return seen;
        }

        for (final wait in [0, 56, 250, 1000]) {
          final actual = await frames(from(), wait);
          final expected = await frames(to(), wait);
          for (final (i, bytes) in actual.indexed) {
            expect(
              differing(bytes, expected[i]),
              isNull,
              reason: '換配色 $wait 毫秒後打開，露出來的第 $i 格還有舊的顏色',
            );
          }
        }
      });
    }
  }

  testWidgets('收著時換配色、目錄拆掉後再打開：和沒換過的一模一樣，建的格數和第一次打開一樣', (tester) async {
    final screen = GlobalKey();
    Future<Uint8List> shot() async {
      final boundary =
          screen.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      return (await tester.runAsync(() async {
        final image = await boundary.toImage();
        final bytes = await image.toByteData();
        image.dispose();
        return bytes!.buffer.asUint8List();
      }))!;
    }

    /// 打開，數看得到的列幾格建完；滑出多快還看電腦當下忙不忙，不能數。
    Future<int> framesToBuild() async {
      panel.open();
      var count = 0;
      do {
        await tester.pump(const Duration(milliseconds: 8));
        expect(++count, lessThan(100), reason: '一直沒建完');
        if (blanks(tester).isNotEmpty) {
          expect(
            left(tester),
            -tester.getSize(find.byType(Drawer)).width,
            reason: '還沒建完就露出來',
          );
        }
      } while (blanks(tester).isNotEmpty);
      return count;
    }

    /// 搜尋過、切到書籤捲走後收起，[recolour] 時換成淺色；再打開，交回目錄與
    /// 書籤兩頁的畫面。
    Future<List<Uint8List>> reopened({required bool recolour}) async {
      await tester.pumpWidget(const SizedBox());
      await pump(tester, screen: screen);
      if (recolour) theme.value = ThemeData.dark();
      final first = await framesToBuild();
      await openFully(tester);
      await tester.tap(find.byIcon(Icons.search_rounded));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText), '章29');
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.byType(EditableText))).pop();
      await tester.pumpAndSettle();
      expect(shown('章100'), findsNothing, reason: '正在搜尋');
      await tester.tap(find.text('書籤'));
      await tester.pumpAndSettle();
      await tester.drag(find.text('書籤2'), const Offset(0, -500));
      await tester.pumpAndSettle();
      panel.close();
      await tester.pumpAndSettle();
      current.value = 200;
      if (recolour) theme.value = ThemeData.light();
      await tester.pump();
      await tester.pumpAndSettle(AppMotion.stillGap);
      await tester.pump(AppMotion.stillGap);
      await tester.pump();
      expect(
        find.byType(ReaderChaptersDrawer, skipOffstage: false),
        recolour ? findsNothing : findsOneWidget,
      );
      final again = await framesToBuild();
      if (recolour) expect(again, first);
      await openFully(tester);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      final toc = await shot();
      await tester.tap(find.text('書籤'));
      await tester.pumpAndSettle();
      return [toc, await shot()];
    }

    final actual = await reopened(recolour: true);
    final expected = await reopened(recolour: false);
    expect(differing(actual[0], expected[0]), isNull, reason: '目錄');
    expect(differing(actual[1], expected[1]), isNull, reason: '書籤');
  });

  testWidgets('拖曳鈕按住時重新整理目錄：顏色與拖動都不中斷', (tester) async {
    await pump(tester);
    await openFully(tester);
    await tester.drag(find.text('章100'), const Offset(0, -60));
    await tester.pump(const Duration(milliseconds: 300));
    final thumb = find.bySemanticsLabel('快速捲動目錄');
    final finger = await tester.startGesture(tester.getCenter(thumb));
    await finger.moveBy(const Offset(0, 40));
    await tester.pump(const Duration(milliseconds: 16));
    final before = tester.getCenter(thumb).dy;
    theme.value = ThemeData.dark();
    await tester.pump(const Duration(milliseconds: 16));
    await finger.moveBy(const Offset(0, 60));
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.getCenter(thumb).dy, closeTo(before + 60, 1));
    await finger.up();
    await tester.pumpAndSettle(const Duration(seconds: 1));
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
