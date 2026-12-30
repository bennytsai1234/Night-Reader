import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/lists/drag_reorder.dart';
import 'package:night_reader/shared/widgets/lists/list_swap.dart';

/// 捲到深處換掉整份清單：只建看得到的那幾列，不從第一列一路建下來。
void main() {
  late ValueNotifier<List<int>> ids;
  late ScrollController controller;
  final built = <int>[];

  /// 每一列高度不同，和 App 的規則、書源一樣。
  double mixed(int id) => 56.0 + id % 5 * 12;

  /// 一段都矮、一段都高：照畫面上的平均推算差最多。
  double inRuns(int id) => id ~/ 30 % 2 == 0 ? 48 : 150;

  late double Function(int id) heightOf;
  setUp(() => heightOf = mixed);

  Future<void> pumpList(WidgetTester tester, List<int> first) async {
    ids = ValueNotifier(first);
    addTearDown(ids.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: ids,
            builder: (context, list, _) => DragReorder(
              ids: list,
              onReorder: (_) {},
              // 看法一直不變：每次都直接更新畫面上這一份。
              child: ListSwap(
                view: 0,
                builder: (_, scroll) => CustomScrollView(
                  controller: (controller = scroll),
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
      expect(await swap(tester, next), lessThan(40), reason: '${next.take(3)}');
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

    final reversed = all.reversed.toList();
    final half = [
      for (final i in all)
        if (i.isEven) i,
    ];
    for (final (name, from, to) in [
      ('反轉', all, reversed),
      ('轉回來', reversed, all),
      ('篩一半', all, half),
      ('回到全部', half, all),
    ]) {
      testWidgets('$name之後${fling ? '甩' : '拖'}回最上面，途中不頓', (tester) async {
        // 同一格換成別的列，高度差很多。
        heightOf = inRuns;
        await pumpList(tester, from);
        controller.jumpTo(5000);
        await tester.pumpAndSettle();
        await swap(tester, to);
        await backToTop(tester, fling: fling);
      });
    }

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

  /// 從第一列一路排下來時，看得到的列該在哪裡。
  void expectExact(WidgetTester tester, String reason) {
    final rows = shown(tester);
    expect(rows.length, greaterThan(3), reason: reason);
    var at = 80 - controller.offset;
    for (final id in ids.value) {
      if (rows[id] case final y?) {
        expect(y, moreOrLessEquals(at, epsilon: 0.01), reason: '$reason 列$id');
      }
      at += heightOf(id);
    }
  }

  for (final (name, height) in [('混合', mixed), ('成段差很多', inRuns)]) {
    testWidgets('列高$name，深處改一列：每一列的位置和從第一列排下來一樣', (tester) async {
      heightOf = height;
      await pumpList(tester, all);
      for (final offset in [9000.0, 9700.0, 12345.0]) {
        for (final upper in [true, false]) {
          for (final (what, change) in <(String, List<int> Function(int))>[
            ('置頂', (id) => [id, ...all.where((i) => i != id)]),
            ('刪除', (id) => [...all.where((i) => i != id)]),
            ('移到最後', (id) => [...all.where((i) => i != id), id]),
            ('插入', (id) => [...all]..insert(all.indexOf(id), 1004)),
            ('插在後面', (id) => [...all]..insert(all.indexOf(id) + 1, 1030)),
            (
              '和下一列對調',
              (id) => [...all]
                ..remove(id)
                ..insert(all.indexOf(id) + 1, id),
            ),
          ]) {
            await swap(tester, all);
            await tester.pumpAndSettle();
            controller.jumpTo(offset);
            await tester.pumpAndSettle();
            final where = '$what${upper ? '上' : '下'}半 $offset';
            expectExact(tester, '$where 之前');
            final rows = shown(tester).entries.where(
              (row) => upper
                  ? row.value > 0 && row.value < 250
                  : row.value > 330 && row.value < 560,
            );
            final built = await swap(tester, change(rows.first.key));
            expect(built, lessThan(40), reason: where);
            await tester.pumpAndSettle();
            expect(controller.offset, offset, reason: where);
            expectExact(tester, where);
          }
        }
      }
    });
  }

  /// 每一格往下走、不往回跳，走到最上面。
  Future<void> watchToTop(
    WidgetTester tester, {
    required int ms,
    int ignoring = -1,
  }) async {
    var before = shown(tester);
    for (var i = 0; i < 4000 && controller.offset > 0; i++) {
      await tester.pump(Duration(milliseconds: ms));
      final now = shown(tester);
      for (final MapEntry(:key, :value) in now.entries) {
        if (before[key] case final from? when key != ignoring) {
          expect(value, greaterThanOrEqualTo(from - 0.01), reason: '第 $i 格');
        }
      }
      before = now;
    }
    expect(controller.offset, 0);
  }

  /// 深處換掉整份，位置是推算的：真正的上面比推算的矮、高、或一段一段差很多。
  final guesses = <(String, double Function(int), List<int> Function())>[
    (
      '混合',
      mixed,
      () => [
        for (final i in all)
          if ('$i'.startsWith('1')) i,
      ],
    ),
    ('上面矮', (id) => id < 90 ? 48 : 150, () => range(0, 150)),
    ('上面高', (id) => id < 90 ? 150 : 48, () => range(0, 200)),
    ('成段', inRuns, () => all.reversed.toList()),
  ];
  Future<void> guess(
    WidgetTester tester,
    double Function(int) height,
    List<int> next,
  ) async {
    heightOf = height;
    await pumpList(tester, range(1000, 300));
    controller.jumpTo(12000);
    await tester.pumpAndSettle();
    expect(await swap(tester, next), lessThan(40));
    await tester.pumpAndSettle();
  }

  for (final (name, height, next) in guesses) {
    for (final ms in [8, 33, 120]) {
      testWidgets('換過之後點狀態列回最上面（$name，一格 $ms 毫秒）：不往回跳', (tester) async {
        await guess(tester, height, next());
        unawaited(
          controller.animateTo(
            0,
            duration: const Duration(milliseconds: 1000),
            curve: Curves.linearToEaseOut,
          ),
        );
        await watchToTop(tester, ms: ms);
        expectExact(tester, '回到最上面');
        await expectStill(tester);
      });
    }

    testWidgets('換過之後跳到別的位置（$name）：停在指定的地方', (tester) async {
      await guess(tester, height, next());
      controller.jumpTo(4000);
      await tester.pump();
      expect(controller.offset, 4000);
      await expectStill(tester);
      controller.jumpTo(100);
      await tester.pump();
      expect(controller.offset, 100);
      expectExact(tester, '跳到頂端附近');
      await expectStill(tester);
      await guess(tester, height, next());
      controller.jumpTo(0);
      await tester.pump();
      expect(controller.offset, 0);
      expectExact(tester, '跳到最上面');
      await expectStill(tester);
    });

    testWidgets('換過之後拖著一列到上緣，自動捲到最上面（$name）：不往回跳', (tester) async {
      await guess(tester, height, next());
      final held = shown(tester).entries.firstWhere((row) => row.value > 200);
      final finger = await tester.startGesture(Offset(8, held.value + 8));
      await tester.pump(const Duration(seconds: 1));
      await finger.moveTo(const Offset(8, 100));
      await tester.pump(const Duration(milliseconds: 8));
      await finger.moveTo(const Offset(8, 8));
      await tester.pump(const Duration(milliseconds: 8));
      expect(tester.binding.hasScheduledFrame, isTrue);
      await watchToTop(tester, ms: 8, ignoring: held.key);
      await finger.up();
      await tester.pumpAndSettle();
      expect(controller.offset, 0);
      expect(shown(tester)[ids.value.first], 80);
    });
  }

  testWidgets('隨機換清單、跳、甩混在一起：排得完，不出錯', (tester) async {
    // 有的列收合成 0 高。
    heightOf = (id) => id % 7 == 0 ? 0 : mixed(id);
    for (var seed = 0; seed < 40; seed++) {
      final random = Random(seed);
      await tester.pumpWidget(const SizedBox());
      await pumpList(tester, range(0, 120));
      for (var step = 0; step < 14; step++) {
        final list = [...ids.value];
        final near = min(
          list.length - 1,
          controller.offset ~/ 74 + random.nextInt(9),
        );
        switch (random.nextInt(9)) {
          case 0:
            controller.jumpTo(
              random.nextDouble() * controller.position.maxScrollExtent,
            );
          case 1 when list.length > 2:
            list.insert(0, list.removeAt(near));
          case 2 when list.length > 2:
            list.add(list.removeAt(near));
          case 3 when list.length > 2:
            list.removeAt(near);
          case 4:
            list.insert(max(near, 0), 1000 + seed * 20 + step);
          case 5:
            list.setAll(0, list.reversed.toList());
          case 6:
            list.removeWhere((i) => i.isOdd);
          case 7:
            await tester.fling(
              find.byType(CustomScrollView),
              Offset(0, random.nextBool() ? 300 : -300),
              4000,
            );
          case _:
            list.shuffle(random);
        }
        ids.value = list;
        for (var i = random.nextInt(4); i >= 0; i--) {
          await tester.pump(Duration(milliseconds: 8 + random.nextInt(60)));
          expect(tester.takeException(), isNull, reason: '第 $seed 組第 $step 步');
        }
      }
      await tester.pumpAndSettle();
    }
  });

  testWidgets('捲到深處換看法：還沒輪到的列照平均的高度佔位，不必先排出真正的高度', (tester) async {
    final view = ValueNotifier(0);
    addTearDown(view.dispose);
    late ScrollController controller;
    var measured = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: view,
            builder: (context, name, _) => DragReorder(
              ids: range(0, 300),
              onReorder: (_) {},
              child: ListSwap(
                view: name,
                builder: (_, scroll) => CustomScrollView(
                  controller: (controller = scroll),
                  slivers: [
                    DragReorderSliverList.builder(
                      itemCount: 300,
                      itemBuilder: (context, i) => ListSwapSlot(
                        placeholderBuilder: (_) {
                          measured++;
                          return SizedBox(height: mixed(i));
                        },
                        child: SizedBox(height: mixed(i), child: Text('$name')),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    controller.jumpTo(5000);
    await tester.pumpAndSettle();
    view.value = 1;
    await tester.pumpAndSettle();
    expect(find.text('1').hitTestable(), findsWidgets);
    expect(controller.offset, moreOrLessEquals(5000, epsilon: 150));
    expect(measured, 0);
  });
}
