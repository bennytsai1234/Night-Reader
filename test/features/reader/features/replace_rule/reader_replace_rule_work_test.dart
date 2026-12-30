import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/sync/replace_rule_sync.dart';
import 'package:night_reader/features/reader/features/replace_rule/reader_replace_rule_page.dart';
import 'package:night_reader/features/replace_rule/widgets/replace_rule_import_sheet.dart';
import 'package:night_reader/features/reader/features/replace_rule/reader_replace_rule_select_bar.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/bar_text_button.dart';
import 'package:night_reader/shared/widgets/lists/grouped_row.dart';
import 'package:night_reader/shared/widgets/lists/list_swap.dart';
import 'package:night_reader/shared/widgets/lists/selection_circle.dart';
import 'package:night_reader/shared/widgets/lists/swipe_actions.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';

import '../../../../support/painted_rows.dart';
import '../../../../support/screen.dart';
import '../../../../support/settle_io.dart';

/// 替換規則清單的每個操作，每一幀做多少事（ADR 0037）。
void main() {
  late AppDatabase db;
  late ReplaceRuleDao dao;

  setUp(() async {
    await GetIt.instance.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = ReplaceRuleDao(db);
    GetIt.instance.registerSingleton<ReplaceRuleDao>(dao);
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  Future<void> openPage(WidgetTester tester, {int count = 40}) async {
    await tester.runAsync(() async {
      for (var i = 0; i < count; i++) {
        await dao.upsert(
          ReplaceRule(id: i + 1, name: '規則$i號', pattern: 'p$i', order: i),
        );
      }
    });
    useScreen(tester, const Size(1080, 2400), 3);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const ReaderReplaceRulePage(),
      ),
    );
    await settleIo(tester);
  }

  /// 做 [action] 推到停下，每一幀重建了幾列規則的字（一列兩段）。
  Future<List<int>> rowsPerFrame(
    WidgetTester tester,
    Future<void> Function() action,
  ) async {
    final frames = <int>[];
    var texts = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is! DragOverflowText) return;
      // 頁首的標題也是 [DragOverflowText]，只數清單裡的。
      if (element.findAncestorWidgetOfExactType<ListView>() == null &&
          element.findAncestorWidgetOfExactType<CustomScrollView>() == null &&
          element.findAncestorWidgetOfExactType<BoxScrollView>() == null &&
          element.findAncestorStateOfType<ScrollableState>() == null) {
        return;
      }
      texts++;
    };
    try {
      await action();
      for (var i = 0; i < 100; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        texts = 0;
        await tester.pump(const Duration(milliseconds: 8));
        frames.add((texts / 2).ceil());
      }
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    return frames;
  }

  Finder rule(int i) => find.text('規則$i號').hitTestable();

  testWidgets('開關一條只重建那一列', (tester) async {
    await openPage(tester);
    final rows = await rowsPerFrame(
      tester,
      () => tester.tap(find.byType(GroupedSwitch).at(1)),
    );
    expect(rows.reduce((a, b) => a + b), 1);
    expect(find.text('已停用'), findsOneWidget);
    expect(
      tester.widget<GroupedSwitch>(find.byType(GroupedSwitch).at(1)).value,
      isFalse,
    );
    // 再開回來：拿到的是最新的那一條。
    await tester.tap(find.byType(GroupedSwitch).at(1));
    await settleIo(tester);
    expect(find.text('已停用'), findsNothing);
  });

  testWidgets('進出多選、勾一條、全選都不重建列裡的字', (tester) async {
    await openPage(tester);
    await tester.longPress(rule(2));
    await tester.pumpAndSettle();
    final enter = await rowsPerFrame(tester, () => tester.tap(find.text('選取')));
    // 長按選單的浮起預覽收掉時有它自己的那一列。
    expect(enter.reduce((a, b) => a + b), lessThanOrEqualTo(1));
    Iterable<bool> circles() => tester
        .widgetList<SelectionCircle>(find.byType(SelectionCircle))
        .map((circle) => circle.selected);
    expect(circles().where((on) => on), hasLength(1));

    expect(
      await rowsPerFrame(tester, () => tester.tap(rule(4))),
      everyElement(0),
    );
    expect(circles().where((on) => on), hasLength(2));
    expect(find.text('2/40'), findsOneWidget);
    expect(
      await rowsPerFrame(tester, () => tester.tap(find.text('全選'))),
      everyElement(0),
    );
    expect(circles(), everyElement(isTrue));
    expect(
      await rowsPerFrame(tester, () => tester.tap(find.text('完成'))),
      everyElement(0),
    );
    expect(find.text('完成'), findsNothing);
    expect(find.byType(GroupedSwitch), findsWidgets);
  });

  testWidgets('進多選那一格：列的底不重建，工具列的按鈕下一格才建', (tester) async {
    await openPage(tester);
    await tester.longPress(rule(2));
    await tester.pumpAndSettle();
    var surfaces = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is Material &&
          element.findAncestorWidgetOfExactType<SwipeActions>() != null) {
        surfaces++;
      }
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    await tester.tap(find.text('選取'));
    var frames = 0;
    while (find.text('完成').evaluate().isEmpty && frames++ < 40) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    debugOnRebuildDirtyWidget = null;
    expect(surfaces, 0);
    final buttons = find.descendant(
      of: find.byType(ReaderReplaceRuleSelectBar),
      matching: find.byType(BarTextButton),
    );
    expect(buttons, findsNothing);
    await tester.pump(const Duration(milliseconds: 8));
    expect(buttons, findsNWidgets(3));
  });

  testWidgets('進多選的第一格：正要淡出的開關是原本那一個，不重建一份', (tester) async {
    await openPage(tester);
    await tester.longPress(rule(2));
    await tester.pumpAndSettle();
    Set<Element> switches() => find
        .descendant(
          of: find.byType(ReaderReplaceRulePage),
          matching: find.byType(GroupedSwitch),
        )
        .evaluate()
        .toSet();
    final before = switches();
    expect(before, isNotEmpty);
    await tester.tap(find.text('選取'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      expect(switches().difference(before), isEmpty, reason: '第 $i 格');
    }
  });

  testWidgets('搜尋、置頂時一幀最多建一列，建好前留著原本的清單', (tester) async {
    await openPage(tester);
    final search = await rowsPerFrame(
      tester,
      () => tester.enterText(find.byType(TextField), '規則1'),
    );
    expect(search, everyElement(lessThanOrEqualTo(1)));
    expect(rule(0), findsNothing);
    expect(rule(11), findsOneWidget);
    final clear = await rowsPerFrame(
      tester,
      () => tester.enterText(find.byType(TextField), ''),
    );
    expect(clear, everyElement(lessThanOrEqualTo(1)));
    expect(rule(0), findsOneWidget);

    await tester.longPress(rule(3));
    await tester.pumpAndSettle();
    final top = await rowsPerFrame(tester, () => tester.tap(find.text('置頂')));
    expect(top, everyElement(lessThanOrEqualTo(1)));
    expect(
      tester.getTopLeft(rule(3)).dy,
      lessThan(tester.getTopLeft(rule(0)).dy),
    );
  });

  testWidgets('搜尋不到再清除，清單照樣回來', (tester) async {
    await openPage(tester);
    await tester.enterText(find.byType(TextField), '沒有這條');
    await settleIo(tester);
    expect(find.text('找不到符合條件的規則').hitTestable(), findsOneWidget);
    await tester.tap(find.text('清除搜尋'));
    await tester.pumpAndSettle();
    expect(rule(0), findsOneWidget);
    expect(find.text('找不到符合條件的規則'), findsNothing);
  });

  ScrollPosition position(WidgetTester tester) =>
      PrimaryScrollController.of(tester.element(find.byType(Scrollable).first))
          .position;

  testWidgets('捲到深處換搜尋字：很快換上，那一幀就停在新的底', (tester) async {
    await openPage(tester, count: 300);
    position(tester).jumpTo(12000);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '規則1');
    await tester.pump();
    // 符合的有 111 條，比捲到的位置短。
    final offsets = <double>[];
    var waited = 0;
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final at = position(tester).pixels;
      if (offsets.lastOrNull != at) offsets.add(at);
      if (rule(199).evaluate().isEmpty) waited += 16;
    }
    expect(waited, lessThanOrEqualTo(ListSwap.longestWait.inMilliseconds + 48));
    expect(rule(199), findsOneWidget);
    expect(rule(299), findsNothing);
    // 途中只有原本的位置與新的底，不往回滑。
    expect(offsets, [12000, position(tester).maxScrollExtent]);
  });

  for (final coasting in [false, true]) {
    for (final ms in [8, 16, 33, 50]) {
      testWidgets('捲到深處搜尋、結果變短，備著時${coasting ? '還在滑' : '手指拖著'}'
          '（一格 $ms 毫秒）：每一格都有規則，手指照樣拖得動', (tester) async {
        await openPage(tester, count: 300);
        position(tester).jumpTo(12000);
        await tester.pumpAndSettle();
        // 先打開鍵盤，下面換字時清單的高度不變。
        await tester.enterText(find.byType(TextField), '規則');
        await settleIo(tester);
        position(tester).jumpTo(12000);
        await tester.pumpAndSettle();
        List<Element> shown() =>
            paintedRows(tester, find.textContaining(RegExp(r'^規則\d+號')));
        final finger = await tester.startGesture(const Offset(200, 600));
        var time = Duration.zero;
        Future<void> move(double by) async {
          time += Duration(milliseconds: ms);
          await finger.moveBy(Offset(0, by), timeStamp: time);
          await tester.pump(Duration(milliseconds: ms));
        }

        if (coasting) {
          for (var i = 0; i < 6; i++) {
            time += const Duration(milliseconds: 8);
            await finger.moveBy(const Offset(0, -16), timeStamp: time);
            await tester.pump(const Duration(milliseconds: 8));
          }
          await finger.up(timeStamp: time);
          await tester.pump(Duration(milliseconds: ms));
          expect(position(tester).isScrollingNotifier.value, isTrue);
        }
        await tester.enterText(find.byType(TextField), '規則1');
        for (var i = 0; i < 40; i++) {
          if (coasting) {
            await tester.pump(Duration(milliseconds: ms));
          } else {
            await move(-15);
          }
          expect(shown(), isNotEmpty, reason: '第 $i 格');
        }
        expect(rule(299), findsNothing);
        if (!coasting) {
          final from = position(tester).pixels;
          await move(20);
          expect(from - position(tester).pixels, moreOrLessEquals(20));
          await finger.up(timeStamp: time);
        }
        await tester.pumpAndSettle();
        expect(position(tester).outOfRange, isFalse);
        expect(shown(), isNotEmpty);
      });
    }
  }

  testWidgets('捲到深處按著一條時換了結果：那一條還在，長按照樣開選單', (tester) async {
    await openPage(tester, count: 300);
    position(tester).jumpTo(12000);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '規則');
    await settleIo(tester);
    position(tester).jumpTo(12000);
    await tester.pumpAndSettle();
    final pressed = find.textContaining(RegExp(r'^規則\d+號')).hitTestable().at(2);
    final finger = await tester.startGesture(tester.getCenter(pressed));
    await tester.enterText(find.byType(TextField), '規');
    for (var i = 0; i < 80; i++) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    await finger.up();
    await tester.pumpAndSettle();
    expect(find.text('置頂'), findsOneWidget);
  });

  for (final pushed in [false, true]) {
    testWidgets('捲到深處換搜尋字${pushed ? '（推入的頁面）' : ''}：只建附近的列', (tester) async {
      await openPage(tester, count: 300);
      if (pushed) {
        // 推入的頁面進場時先建好的第一列會一直留著。
        unawaited(
          tester
              .state<NavigatorState>(find.byType(Navigator).first)
              .push(
                MaterialPageRoute<void>(
                  builder: (_) => const ReaderReplaceRulePage(),
                ),
              ),
        );
        for (var i = 0; i < 100; i++) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump(const Duration(milliseconds: 8));
        }
      }
      position(tester).jumpTo(12000);
      await settleIo(tester);
      for (final word in ['規則1', '規則2', '']) {
        final rows = await rowsPerFrame(
          tester,
          () => tester.enterText(find.byType(TextField), word),
        );
        expect(rows, everyElement(lessThanOrEqualTo(2)), reason: '搜尋「$word」');
      }
    });
  }

  testWidgets('已經在最上面的再置頂：順序沒變，接著刪除馬上換', (tester) async {
    await openPage(tester);
    Future<void> menu(int i, String action) async {
      await tester.longPress(rule(i));
      await tester.pumpAndSettle();
      await tester.tap(find.text(action));
      await settleIo(tester);
      await tester.pumpAndSettle();
    }

    await menu(0, '置頂');
    await tester.runAsync(() => dao.deleteById(3));
    ReplaceRuleSync.applied.value++;
    var frames = 0;
    while (rule(2).evaluate().isNotEmpty && frames < 40) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      // 讀到的那一幀就要換上：底下另外排的話這裡會兩份都在。
      await tester.pump(const Duration(milliseconds: 8));
      frames++;
      expect(
        find.text('規則5號', skipOffstage: false).evaluate().length,
        1,
        reason: '第 $frames 幀在底下重排',
      );
    }
    expect(rule(2), findsNothing);
  });

  testWidgets('開著時從外面的連結匯入規則，清單馬上看得到', (tester) async {
    await openPage(tester, count: 1);
    final done = importReplaceRulesWithPreview(
      tester.element(find.byType(ReaderReplaceRulePage)),
      '[{"id":1700000000006,"name":"外面來的","pattern":"乙","isEnabled":true}]',
      dao: dao,
    );
    await settleIo(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.text('匯入 1 個'));
    for (var i = 0; i < 2; i++) {
      await settleIo(tester);
      await tester.pumpAndSettle();
    }
    await done;

    expect(find.text('外面來的'), findsOneWidget);
  });

  testWidgets('搜尋中刪掉唯一一條，之後同步進來不符合的：說找不到，不說還沒有', (tester) async {
    await openPage(tester, count: 1);
    await tester.enterText(find.byType(TextField), '規則0');
    await settleIo(tester);
    await tester.pumpAndSettle();
    await tester.runAsync(() => dao.deleteById(1));
    ReplaceRuleSync.applied.value++;
    await settleIo(tester);
    await tester.pumpAndSettle();
    expect(find.text('還沒有替換規則').hitTestable(), findsOneWidget);

    await tester.runAsync(
      () => dao.upsert(ReplaceRule(id: 9, name: '別的', pattern: 'x')),
    );
    ReplaceRuleSync.applied.value++;
    await settleIo(tester);
    await tester.pumpAndSettle();
    expect(find.text('找不到符合條件的規則').hitTestable(), findsOneWidget);
    expect(find.text('還沒有替換規則'), findsNothing);

    // 又刪光：換回「還沒有」。
    await tester.runAsync(() => dao.deleteById(9));
    ReplaceRuleSync.applied.value++;
    await settleIo(tester);
    await tester.pumpAndSettle();
    expect(find.text('還沒有替換規則').hitTestable(), findsOneWidget);
  });
}
