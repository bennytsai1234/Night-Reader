import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

/// 說明的字趁頁面靜止先量好，打開面板那一幀不必再排（ADR 0037 策略一）。
void main() {
  List<String> help(int count) => [
    for (var i = 0; i < count; i++) '第$i件事，${'說明常常不只一行，' * 6}',
  ];
  final items = help(12);

  Widget app({double scale = 1, List<String>? lines}) => MaterialApp(
    theme: buildAppTheme(AppStyle.paper, Brightness.light),
    // 包在換頁外面：面板和頁面同一個字級。
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: Scaffold(
      body: ListView(
        children: [
          GroupedSection(
            children: [
              GroupedHelpRow(
                title: '會送出什麼',
                sections: [(heading: '一直都有', items: lines ?? items)],
              ),
            ],
          ),
        ],
      ),
    ),
  );

  void useScreen(WidgetTester tester, Size size) {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    GroupedItemShape.forgetParagraphs();
  }

  /// 頁面停住，[frames] 幀；回傳每一幀新排了幾段字。
  Future<List<int>> rest(WidgetTester tester, {int frames = 12}) async {
    await tester.pump(AppMotion.stillGap);
    final measured = <int>[];
    var before = GroupedItemShape.paragraphsLaidOut;
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final now = GroupedItemShape.paragraphsLaidOut;
      measured.add(now - before);
      before = now;
    }
    return measured;
  }

  /// 打開面板那一幀新排了幾段字。
  Future<int> open(WidgetTester tester) async {
    await tester.tap(find.text('會送出什麼'));
    final before = GroupedItemShape.paragraphsLaidOut;
    await tester.pump();
    return GroupedItemShape.paragraphsLaidOut - before;
  }

  for (final (name, size) in [
    ('直的手機', const Size(400, 800)),
    ('比面板寬的畫面', const Size(1000, 800)),
  ]) {
    testWidgets('$name：停住時分幾幀量完，打開時一段都不用排', (tester) async {
      useScreen(tester, size);
      await tester.pumpWidget(app());
      final start = GroupedItemShape.paragraphsLaidOut;
      final measured = await rest(tester);
      expect(measured, everyElement(lessThanOrEqualTo(4)));
      expect(GroupedItemShape.paragraphsLaidOut - start, items.length);
      expect(await open(tester), 0);
      await tester.pumpAndSettle();
      expect(find.text(items.first), findsOneWidget);
    });
  }

  for (final count in [200, 250]) {
    testWidgets('說明有 $count 段也量得完，量完就不再排下一幀', (tester) async {
      useScreen(tester, const Size(400, 800));
      await tester.pumpWidget(app(lines: help(count)));
      final start = GroupedItemShape.paragraphsLaidOut;
      await rest(tester, frames: count ~/ 4 + 8);
      expect(GroupedItemShape.paragraphsLaidOut - start, count);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  }

  testWidgets('說明多到記不住時，靜止的頁面不會一直排下一幀', (tester) async {
    useScreen(tester, const Size(400, 800));
    await tester.pumpWidget(app(lines: help(300)));
    await rest(tester, frames: 90);
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(await rest(tester), everyElement(0));
  });

  testWidgets('字放大了就照新的字級重量', (tester) async {
    useScreen(tester, const Size(400, 800));
    await tester.pumpWidget(app());
    await rest(tester);
    await tester.pumpWidget(app(scale: 1.5));
    final start = GroupedItemShape.paragraphsLaidOut;
    await rest(tester);
    expect(GroupedItemShape.paragraphsLaidOut - start, items.length);
  });

  testWidgets('手指按著不量，放開停住才接著量', (tester) async {
    useScreen(tester, const Size(400, 800));
    await tester.pumpWidget(app());
    final start = GroupedItemShape.paragraphsLaidOut;
    final finger = await tester.startGesture(const Offset(200, 600));
    await rest(tester);
    expect(GroupedItemShape.paragraphsLaidOut, start);
    await finger.up();
    await rest(tester);
    expect(GroupedItemShape.paragraphsLaidOut - start, items.length);
  });

  testWidgets('還沒量就點，照樣打開，沒有多排', (tester) async {
    useScreen(tester, const Size(400, 800));
    await tester.pumpWidget(app());
    expect(await open(tester), lessThanOrEqualTo(items.length));
    await tester.pumpAndSettle();
    expect(find.text(items.first), findsOneWidget);
  });
}
