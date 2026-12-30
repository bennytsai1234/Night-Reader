// 跳章與改字號時，閱讀頁只有真的跟著變的那幾塊重建；選單、章節按鈕與
// 進度條不跟著整頁重畫（ADR 0037 策略二）。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/brightness/reader_brightness_bar.dart';
import 'package:night_reader/features/reader/features/menu/reader_bottom_menu.dart';
import 'package:night_reader/features/reader/features/menu/reader_top_menu.dart';
import 'package:night_reader/features/reader/screen/reader_chapters_drawer.dart';
import 'package:night_reader/features/reader/screen/reader_page.dart';
import 'package:night_reader/features/reader/screen/reader_page_shell.dart';
import 'package:night_reader/features/reader/session/reader_read_time_scope.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

void main() {
  /// 做 [action]，先推一格讓按下的回饋畫完，再推兩格，數每一種元件
  /// 被重建幾次；按下那一刻自己的回彈不算（那不是整頁重建）。
  /// 給了 [within] 就只數它自己與裡面的。
  Future<Map<Type, int>> countRebuilds(
    WidgetTester tester,
    Future<void> Function() action, {
    Type? within,
  }) async {
    final rebuilds = <Type, int>{};
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      final type = element.widget.runtimeType;
      if (within != null && type != within) {
        var inside = false;
        element.visitAncestorElements((ancestor) {
          inside = ancestor.widget.runtimeType == within;
          return !inside;
        });
        if (!inside) return;
      }
      rebuilds[type] = (rebuilds[type] ?? 0) + 1;
    };
    try {
      await action();
      // 按下的回饋（按鈕自己的 pressed 狀態）在這一格；閱讀頁的重建排在
      // 這一格結束後，下一格才畫。
      await tester.pump(const Duration(milliseconds: 16));
      rebuilds.clear();
      for (var frame = 0; frame < 2; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    return rebuilds;
  }

  void expectMenusUntouched(Map<Type, int> rebuilds, String reason) {
    expect(rebuilds[ReaderPage] ?? 0, 0, reason: '$reason：閱讀頁不重建');
    for (final type in [ReaderTopMenu, ReaderBottomMenu, TextButton, Slider]) {
      expect(rebuilds[type] ?? 0, 0, reason: '$reason：不重建 $type');
    }
  }

  /// 跳章真的開始了：不是沒點到、也不是按鈕灰著，測試才不是空過。
  void expectJumpStarted(WidgetTester tester) {
    final runtime = tester
        .widget<ReaderTextView>(find.byType(ReaderTextView))
        .runtime;
    expect(runtime.stateMachine.currentOperation, isNotNull, reason: '跳章已開始');
  }

  Future<void> openAppAndReader(WidgetTester tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
    });
    await pumpApp(tester);
    await openReader(tester);
    await rest(tester);
  }

  testWidgets('打開書一格做一件：換頁、建閱讀頁自己、紙與頁首頁尾', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
    });
    await pumpApp(tester);
    await tester.tap(find.text('夜雨聽書').first);
    int shown(Type type) =>
        find.byType(type, skipOffstage: false).evaluate().length;
    for (var i = 0; i < 60 && shown(ReaderReadTimeScope) == 0; i++) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    expect(shown(ReaderReadTimeScope), 1);
    expect(shown(ReaderPage), 0);
    await tester.pump(const Duration(milliseconds: 8));
    expect(shown(ReaderPage), 1);
    expect(shown(ReaderPageShell), 0);
    await tester.pump(const Duration(milliseconds: 8));
    expect(shown(ReaderPageShell), 1);
    await tearDownApp(tester);
  });

  testWidgets('選單點「下一章」不重建上下選單、章節按鈕與進度條', (tester) async {
    await openAppAndReader(tester);
    await showReaderMenu(tester);

    final rebuilds = await countRebuilds(
      tester,
      () => tester.tap(find.text('下一章')),
    );
    expectJumpStarted(tester);
    expectMenusUntouched(rebuilds, '選單跳下一章');
    await tearDownApp(tester);
  });

  testWidgets('開目錄就收選單，期間自動翻頁不動，收回才接著讀', (tester) async {
    await openAppAndReader(tester);
    try {
      await showReaderMenu(tester);
      await tester.tap(find.byTooltip('開始自動翻頁'));
      await rest(tester);
      await showReaderMenu(tester);
      final menu = tester.widget<ReaderTopMenu>(find.byType(ReaderTopMenu));
      final view = tester.widget<CustomScrollView>(
        find.descendant(
          of: find.byType(ReaderTextView),
          matching: find.byType(CustomScrollView),
        ),
      );
      final position = view.controller!.position;
      expect(menu.controlsVisible.value, isTrue);
      await tester.tap(find.text('目錄'));
      await settle(tester, const Duration(milliseconds: 800));
      expect(find.byType(ReaderChaptersDrawer), findsOneWidget);
      expect(menu.controlsVisible.value, isFalse);
      final paused = position.pixels;
      await settle(tester, const Duration(seconds: 1));
      expect(position.pixels, paused, reason: '目錄蓋著時不能往前捲');
      await tester.binding.handlePopRoute();
      await settle(tester, const Duration(seconds: 1));
      expect(menu.controlsVisible.value, isFalse);
      expect(position.pixels, greaterThan(paused));
      expect(find.byType(ReaderPage), findsOneWidget);
    } finally {
      await tearDownApp(tester);
    }
  });

  testWidgets('目錄點一章不重建上下選單、章節按鈕與進度條', (tester) async {
    await openAppAndReader(tester);
    await showReaderMenu(tester);
    await tester.tap(find.text('目錄'));
    await settle(tester, const Duration(milliseconds: 800));

    final chapter = find
        .descendant(
          of: find.byType(ReaderChaptersDrawer),
          matching: find.textContaining('書頁之間'),
        )
        .hitTestable()
        .first;
    final rebuilds = await countRebuilds(tester, () => tester.tap(chapter));
    expectJumpStarted(tester);
    expectMenusUntouched(rebuilds, '目錄跳章');
    await tearDownApp(tester);
  });

  testWidgets('日夜切換只在換色那一格重建，收著的目錄連那一格也不重做', (tester) async {
    await openAppAndReader(tester);
    // 看過一次目錄，收起後它留在畫面外。
    await showReaderMenu(tester);
    await tester.tap(find.text('目錄'));
    await rest(tester);
    await tester.binding.handlePopRoute();
    await rest(tester);
    await showReaderMenu(tester);
    expect(
      find.byType(ReaderChaptersDrawer, skipOffstage: false),
      findsOneWidget,
    );

    final toDark = find.byTooltip('切換深色模式');
    final toLight = find.byTooltip('切換淺色模式');
    final wasLight = toDark.evaluate().isNotEmpty;
    // 換色那一格也算：看得到的選單會換色，收著的目錄與它的列不會。
    final inDrawer = <Widget>[];
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is ReaderChaptersDrawer ||
          element.widget is GroupedRow &&
              element.findAncestorWidgetOfExactType<ReaderChaptersDrawer>() !=
                  null) {
        inDrawer.add(element.widget);
      }
    };
    final rebuilds = await countRebuilds(
      tester,
      () => tester.tap(wasLight ? toDark : toLight),
      // 頁首的時間也是 DragOverflowText，剛好跨整分就會多算一次。
      within: ReaderChaptersDrawer,
    );
    // 選單趁舊畫面蓋著，一格換一塊（ReaderMenuLayout）。
    for (var frame = 0; frame < 3; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    debugOnRebuildDirtyWidget = null;
    expect(inDrawer, isEmpty);
    expect(wasLight ? toLight : toDark, findsOneWidget);
    for (final type in [ReaderChaptersDrawer, DragOverflowText, GroupedRow]) {
      expect(rebuilds[type] ?? 0, 0, reason: '不重建 $type');
    }
    await rest(tester);
    await tearDownApp(tester);
  });

  testWidgets('日夜切換：第一格只換頁面，選單之後一格換一批，都換好圓才暈開', (tester) async {
    await openAppAndReader(tester);
    await showReaderMenu(tester);
    // 每一塊第幾格才換。
    final pieces = {
      find.byType(ReaderTopMenu): 1,
      find.byType(ReaderBottomMenu): 2,
      find.byType(ReaderBrightnessBar): 3,
      find.byTooltip('開始自動翻頁'): 3,
    };
    Brightness of(Finder piece) => Theme.of(tester.element(piece)).brightness;
    final readerPage = find.byType(ReaderPage);
    final page = of(readerPage);
    final before = of(pieces.keys.first);
    final after = before == Brightness.dark
        ? Brightness.light
        : Brightness.dark;
    // 蓋圖上的圓有多大：還沒開始暈開時是 0。
    final reveal = find.byWidgetPredicate(
      (widget) =>
          widget is CustomPaint &&
          '${widget.painter.runtimeType}' == '_InkRevealPainter',
    );

    await tester.tap(
      find.byTooltip(page == Brightness.dark ? '切換淺色模式' : '切換深色模式'),
    );
    for (var frame = 0; frame <= 3; frame++) {
      await tester.pump(const Duration(milliseconds: 8));
      expect(of(readerPage), isNot(page), reason: '第 $frame 格');
      for (final MapEntry(key: piece, value: at) in pieces.entries) {
        expect(
          of(piece),
          frame < at ? before : after,
          reason: '第 $frame 格的 $piece',
        );
      }
      expect(reveal, findsOneWidget, reason: '第 $frame 格舊畫面還蓋著');
    }
    await rest(tester);
    expect(reveal, findsNothing);
    expect(pieces.keys.map(of).toSet(), {after});
    await tearDownApp(tester);
  });

  testWidgets('面板裡加大字號不重建上下選單、章節按鈕與進度條', (tester) async {
    await openAppAndReader(tester);
    await showReaderMenu(tester);
    await tester.tap(find.text('排版'));
    await settle(tester, const Duration(milliseconds: 800));

    final rebuilds = await countRebuilds(
      tester,
      () => tester.tap(find.bySemanticsLabel('增加字號')),
    );
    expectMenusUntouched(rebuilds, '面板加大字號');
    // 面板收掉時會提交還沒落地的字號；先收再拆 App，才不會在閱讀頁拆掉後
    // 才用到已經釋放的設定控制器。
    await goBack(tester);
    await rest(tester);
    await tearDownApp(tester);
  });
}
