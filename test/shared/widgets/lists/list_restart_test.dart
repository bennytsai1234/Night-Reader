import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/lists/drag_reorder.dart';

/// 捲到深處換掉整份清單：只建看得到的那幾列，不從第一列一路建下來。
void main() {
  late ValueNotifier<List<int>> ids;
  late ScrollController controller;
  final built = <int>[];

  /// 每一列高度不同，和 App 的規則、書源一樣。
  double heightOf(int id) => 56.0 + id % 5 * 12;

  Future<void> pumpList(WidgetTester tester, List<int> first) async {
    ids = ValueNotifier(first);
    controller = ScrollController();
    addTearDown(ids.dispose);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: ids,
            builder: (context, list, _) => DragReorder(
              ids: list,
              onReorder: (_) {},
              child: CustomScrollView(
                controller: controller,
                slivers: [
                  const SliverPadding(padding: EdgeInsets.only(top: 80)),
                  SliverPadding(
                    padding: const EdgeInsets.only(bottom: 24),
                    sliver: DragReorderSliverList.builder(
                      itemCount: list.length,
                      findChildIndexCallback: DragReorder.indexFinder(list),
                      itemBuilder: (context, i) => DragReorderItem(
                        key: ValueKey(list[i]),
                        id: list[i],
                        child: Builder(
                          builder: (context) {
                            built.add(list[i]);
                            return SizedBox(
                              height: heightOf(list[i]),
                              child: Align(
                                alignment: Alignment.topLeft,
                                child: Text('列${list[i]}'),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  List<int> range(int from, int count) => [
    for (var i = 0; i < count; i++) from + i,
  ];

  Future<int> swap(WidgetTester tester, List<int> next) async {
    built.clear();
    ids.value = next;
    await tester.pump();
    return built.length;
  }

  /// 看得到的列（畫面 600 高）各在哪裡。
  Map<int, double> shown(WidgetTester tester) => {
    for (final element in find.byType(Text).evaluate())
      int.parse((element.widget as Text).data!.substring(1)):
          (element.renderObject! as RenderBox).localToGlobal(Offset.zero).dy,
  };

  /// 一路捲回最上面，每一幀看得到的列一起動、動的距離沒有突然變大：校正位置
  /// 時畫面不跳。
  Future<void> backToTop(WidgetTester tester, {required bool fling}) async {
    var before = shown(tester);
    var last = double.infinity;
    var frames = 0;
    Future<void> check(double? step) async {
      await tester.pump(const Duration(milliseconds: 8));
      final now = shown(tester);
      final moved = [
        for (final MapEntry(:key, :value) in now.entries)
          if (before[key] case final from?) value - from,
      ];
      // 到頂的那一幀只動剩下的一點，還會拉長畫面。
      if (moved.isNotEmpty && controller.offset > 0) {
        for (final by in moved) {
          expect(by, moreOrLessEquals(moved.first, epsilon: 0.01));
        }
        if (step != null) {
          expect(moved.first, moreOrLessEquals(step, epsilon: 0.01));
        } else {
          expect(moved.first, lessThanOrEqualTo(last + 0.5), reason: '越滑越慢');
          expect(moved.first, greaterThanOrEqualTo(-0.01), reason: '不往回跳');
          // 甩出去的第一幀還沒動。
          if (moved.first > 0) last = moved.first;
        }
      }
      before = now;
    }

    if (fling) {
      while (controller.offset > 0 && frames++ < 60) {
        await tester.fling(
          find.byType(CustomScrollView),
          const Offset(0, 300),
          6000,
        );
        before = shown(tester);
        last = double.infinity;
        while (tester.binding.hasScheduledFrame) {
          await check(null);
        }
      }
    } else {
      final finger = await tester.startGesture(const Offset(400, 100));
      await finger.moveBy(const Offset(0, 30));
      await tester.pump();
      before = shown(tester);
      while (controller.offset > 0 && frames++ < 2000) {
        await finger.moveBy(const Offset(0, 45));
        await check(45);
      }
      await finger.up();
      await tester.pumpAndSettle();
    }
    expect(controller.offset, 0);
    expect(shown(tester)[ids.value.first], moreOrLessEquals(80));
  }

  /// 換好之後不再動：不往回滑、不彈。
  Future<void> expectStill(WidgetTester tester) async {
    final rest = controller.offset;
    final rows = shown(tester);
    expect(rows, isNotEmpty);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      expect(controller.offset, rest);
      expect(shown(tester), rows);
    }
  }

  final all = range(0, 300);
  List<int> starting(String digit) => [
    for (final i in all)
      if ('$i'.startsWith(digit)) i,
  ];

  testWidgets('結果變少、超過新的底：只建底部那幾列，同一幀就停在底', (tester) async {
    await pumpList(tester, all);
    controller.jumpTo(12000);
    await tester.pumpAndSettle();
    final found = starting('1');
    expect(await swap(tester, found), lessThan(40), reason: '一共 111 列');
    expect(tester.getBottomLeft(find.byKey(const ValueKey(199))).dy, 576);
    await expectStill(tester);
  });

  testWidgets('換成另一份、反轉、篩一半：位置照舊，只建附近的列', (tester) async {
    await pumpList(tester, all);
    controller.jumpTo(9000);
    await tester.pumpAndSettle();
    for (final next in [
      range(1000, 300),
      all,
      all.reversed.toList(),
      [
        for (final i in all)
          if (i.isEven) i,
      ],
      all,
    ]) {
      expect(await swap(tester, next), lessThan(40));
      expect(controller.offset, 9000);
      expect(shown(tester), isNotEmpty);
    }
  });

  testWidgets('連續換兩次、換完馬上刪一列、換成沒有結果再換回來', (tester) async {
    await pumpList(tester, all);
    controller.jumpTo(12000);
    await tester.pumpAndSettle();
    ids.value = starting('1');
    ids.value = starting('2');
    built.clear();
    await tester.pump();
    expect(built.length, lessThan(40));
    expect(tester.getBottomLeft(find.byKey(const ValueKey(299))).dy, 576);
    expect(await swap(tester, starting('2')..remove(290)), lessThan(40));
    expect(find.text('列290'), findsNothing);
    expect(tester.getBottomLeft(find.byKey(const ValueKey(299))).dy, 576);
    await swap(tester, []);
    expect(controller.offset, 0);
    await swap(tester, all);
    expect(shown(tester)[0], 80);
    expect(tester.takeException(), isNull);
  });

  for (final fling in [false, true]) {
    testWidgets('換過之後${fling ? '甩' : '拖'}回最上面，途中不跳', (tester) async {
      await pumpList(tester, all);
      controller.jumpTo(12000);
      await tester.pumpAndSettle();
      await swap(tester, starting('1'));
      await backToTop(tester, fling: fling);
    });

    // 新的列比畫面上原本的矮很多、高很多：推出來的位置差最多。
    for (final (name, from, to) in [('高換矮', 4, 0), ('矮換高', 0, 4)]) {
      testWidgets('$name之後${fling ? '甩' : '拖'}回最上面，途中不跳', (tester) async {
        List<int> only(int kind, int count) => [
          for (var i = 0; i < count; i++) i * 5 + kind,
        ];
        await pumpList(tester, only(from, 300));
        controller.jumpTo(15000);
        await tester.pumpAndSettle();
        final next = only(to, 120);
        expect(await swap(tester, next), lessThan(60));
        expect(tester.getBottomLeft(find.byKey(ValueKey(next.last))).dy, 576);
        await expectStill(tester);
        await backToTop(tester, fling: fling);
      });
    }
  }

  testWidgets('換清單的同時指定位置：照實際的列高到那裡', (tester) async {
    await pumpList(tester, all);
    controller.jumpTo(12000);
    await tester.pumpAndSettle();
    final next = range(1000, 300);
    final double at =
        80 + next.take(100).fold(0.0, (sum, id) => sum + heightOf(id));
    ids.value = next;
    controller.jumpTo(at);
    await tester.pump();
    expect(shown(tester)[1100], 0);
  });

  testWidgets('新的列高很多、其實還沒到底：畫面照樣排滿，不再動，捲得回最上面', (tester) async {
    List<int> only(int kind, int count) => [
      for (var i = 0; i < count; i++) i * 5 + kind,
    ];
    await pumpList(tester, only(0, 300));
    controller.jumpTo(15000);
    await tester.pumpAndSettle();
    expect(await swap(tester, only(4, 200)), lessThan(40));
    await expectStill(tester);
    await backToTop(tester, fling: true);
  });
}
