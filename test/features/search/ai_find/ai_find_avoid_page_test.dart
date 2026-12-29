import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_find/ai_find_avoid.dart';
import 'package:night_reader/features/search/ai_find/ai_find_avoid_page.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/widgets/lists/swipe_actions.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late SharedPreferences prefs;

  Future<void> pumpPage(WidgetTester tester, List<String> items) async {
    SharedPreferences.setMockInitialValues({AiFindAvoid.key: items});
    prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: AiFindAvoidPage(prefs: prefs),
      ),
    );
    await tester.pump();
  }

  Future<void> deleteBySwipe(WidgetTester tester, String item) async {
    await tester.drag(find.text(item), const Offset(-200, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('刪除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('往左滑刪除，提示可「復原」，放回原本的位置', (tester) async {
    await pumpPage(tester, ['女頻', '後宮', '穿越']);

    await deleteBySwipe(tester, '後宮');
    expect(AiFindAvoid.read(prefs), ['女頻', '穿越']);
    expect(find.text('後宮'), findsNothing);
    expect(find.text('已刪除'), findsOneWidget);

    await tester.tap(find.text('復原'));
    await tester.pumpAndSettle();
    expect(AiFindAvoid.read(prefs), ['女頻', '後宮', '穿越']);
    expect(find.text('後宮'), findsOneWidget);
  });

  testWidgets('項目很多時只建畫面附近的列，刪一項時其他列不重建，之後刪的仍是點的那一項', (tester) async {
    await pumpPage(tester, [for (var i = 0; i < 60; i++) '項目$i。']);
    final rows = find.byType(SwipeActions, skipOffstage: false);
    expect(rows.evaluate().length, lessThan(40));
    Widget rowOf(String item) => tester.widget(
      find.ancestor(of: find.text(item), matching: find.byType(SwipeActions)),
    );
    final kept = rowOf('項目3。');

    await deleteBySwipe(tester, '項目1。');
    expect(rowOf('項目3。'), same(kept));

    await deleteBySwipe(tester, '項目3。');
    final left = AiFindAvoid.read(prefs);
    expect(left, hasLength(58));
    expect(left.take(4), ['項目0。', '項目2。', '項目4。', '項目5。']);
  });

  testWidgets('修改時清空等於刪除，一樣可「復原」放回原位', (tester) async {
    await pumpPage(tester, ['女頻', '後宮', '穿越']);

    await tester.tap(find.text('後宮'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '');
    await tester.tap(find.text('確定'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(AiFindAvoid.read(prefs), ['女頻', '穿越']);
    expect(find.text('已刪除'), findsOneWidget);

    await tester.tap(find.text('復原'));
    await tester.pumpAndSettle();
    expect(AiFindAvoid.read(prefs), ['女頻', '後宮', '穿越']);
  });

  testWidgets('修改成別的字不是刪除，不提示', (tester) async {
    await pumpPage(tester, ['女頻', '後宮']);
    await tester.tap(find.text('後宮'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '穿越');
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    expect(AiFindAvoid.read(prefs), ['女頻', '穿越']);
    expect(find.text('復原'), findsNothing);
  });

  testWidgets('連刪兩項，一次「復原」兩項都回來', (tester) async {
    await pumpPage(tester, ['女頻', '後宮', '穿越']);

    await deleteBySwipe(tester, '女頻');
    await deleteBySwipe(tester, '穿越');
    expect(AiFindAvoid.read(prefs), ['後宮']);
    expect(find.text('已刪除 2 項'), findsOneWidget);

    await tester.tap(find.text('復原'));
    await tester.pumpAndSettle();
    expect(AiFindAvoid.read(prefs), ['女頻', '後宮', '穿越']);
  });

  testWidgets('提示收起後再按不到「復原」，刪掉的不會自己回來', (tester) async {
    await pumpPage(tester, ['女頻', '後宮']);
    await deleteBySwipe(tester, '女頻');
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('復原'), findsNothing);
    expect(AiFindAvoid.read(prefs), ['後宮']);
  });

  testWidgets('清單有內容時從別頁推進來，進場的骨架照每一項畫', (tester) async {
    await pumpPage(tester, []);
    await AiFindAvoid.write(prefs, ['女頻', '後宮']);
    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .push(
            MaterialPageRoute<void>(
              builder: (_) => AiFindAvoidPage(prefs: prefs),
            ),
          ),
    );
    await tester.pumpAndSettle();
    expect(find.text('女頻'), findsOneWidget);
  });
}
